-- Migration: 0033_apertura_reservas_a_las_10.sql
-- Feature: gym-management-app (Olympus)
--
-- Cada bloque de 2 semanas se desbloquea el domingo anterior a las 10:00
-- (hora de España) en lugar de a las 23:59 (migración 0032).
--
--   * La hora de apertura queda en una sola función, reservas_hora_apertura().
--     Para cambiarla otra vez basta redefinir esa función.
--   * reservas_abiertas_hasta() y el mensaje de error de reservar_clase la
--     usan, así que no hay que tocar nada más.
--   * La app lee reservas_abiertas_hasta(), por lo que el candado del
--     calendario se ajusta solo.
--
-- Se redefine reservar_clase (versión 0032, solo cambia el mensaje de error).
--
-- IMPORTANTE: no eliminar los `set_config('app.bono_operacion', ...)`.
-- =====================================================================

-- Hora (de España) a la que se abre cada bloque, el domingo anterior.
create or replace function public.reservas_hora_apertura()
returns time
language sql
immutable
set search_path = public, pg_temp
as $$
    select time '10:00';
$$;

grant execute on function public.reservas_hora_apertura() to authenticated;

-- Último día reservable en este momento (hora de España).
create or replace function public.reservas_abiertas_hasta()
returns date
language sql
stable
set search_path = public, pg_temp
as $$
    -- Al sumar lo que falta hasta medianoche, a la hora de apertura del
    -- domingo la fecha de referencia ya es el lunes siguiente, que es cuando
    -- empieza el bloque nuevo.
    select (date '2026-12-21'
            + ((floor(
                (((((now() at time zone 'Europe/Madrid')
                    + (interval '1 day' - public.reservas_hora_apertura()::interval))
                   )::date)
                 - date '2026-12-21')::numeric / 14
            ))::int + 1) * 14 - 1)::date;
$$;

grant execute on function public.reservas_abiertas_hasta() to authenticated;

create or replace function public.reservar_clase(p_clase_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_user_id      uuid;
    v_aforo        int;
    v_horario      timestamptz;
    v_dia          date;
    v_apertura     date;
    v_saldo        int;
    v_tipo         text;
    v_caduca       date;
    v_cobrar       boolean;
    v_sueltas      int;
    v_confirmadas  int;
    v_esperas      int;
    v_posicion     int;
    v_meses        text[] := array['enero','febrero','marzo','abril','mayo',
        'junio','julio','agosto','septiembre','octubre','noviembre','diciembre'];
begin
    v_user_id := auth.uid();
    if v_user_id is null then
        raise exception 'No autenticado: se requiere una sesion activa'
            using errcode = '42501';
    end if;

    perform set_config('app.bono_operacion', 'on', true);

    select aforo, horario
      into v_aforo, v_horario
      from public.clases
     where id = p_clase_id;

    if not found then
        raise exception 'Clase no encontrada'
            using errcode = 'P0002';
    end if;

    if v_horario <= now() then
        raise exception 'No se puede reservar una clase que ya ha empezado'
            using errcode = 'P0001';
    end if;

    -- Reservas por bloques de 2 semanas: se abren el domingo anterior a la
    -- hora fijada en reservas_hora_apertura().
    v_dia := (v_horario at time zone 'Europe/Madrid')::date;
    if v_dia > public.reservas_abiertas_hasta() then
        -- Domingo anterior al primer lunes del bloque de esa clase.
        v_apertura := date '2026-12-21'
            + (floor((v_dia - date '2026-12-21')::numeric / 14))::int * 14 - 1;
        raise exception 'Las reservas de ese día se abren el domingo % de % a las %',
            extract(day from v_apertura)::int,
            v_meses[extract(month from v_apertura)::int],
            to_char(public.reservas_hora_apertura(), 'HH24:MI')
            using errcode = 'P0001';
    end if;

    select saldo_clases, tipo_cliente, bono_caduca_el
      into v_saldo, v_tipo, v_caduca
      from public.profiles
     where id = v_user_id
       for update;

    if not found then
        raise exception 'Usuario no encontrado'
            using errcode = 'P0002';
    end if;

    -- Se paga con bono solo si es socio de bono, le queda saldo y no ha
    -- caducado; en otro caso la clase se cobra aparte.
    v_cobrar := (v_tipo = 'suelto' or v_saldo <= 0
                 or public.bono_caducado(v_caduca));

    if exists (
        select 1
          from public.reservas
         where clase_id = p_clase_id
           and user_id = v_user_id
    ) then
        raise exception 'Ya existe una reserva para esta clase'
            using errcode = 'P0001';
    end if;

    if exists (
        select 1
          from public.reservas r
          join public.clases c on c.id = r.clase_id
         where r.user_id = v_user_id
           and (c.horario at time zone 'Europe/Madrid')::date
             = (v_horario at time zone 'Europe/Madrid')::date
    ) then
        raise exception 'Ya tienes una clase reservada ese día. Solo puedes apuntarte a una clase por día.'
            using errcode = 'P0001';
    end if;

    -- Máximo 10 clases sueltas por reservar a la vez. La fila del perfil está
    -- bloqueada, así que dos reservas simultáneas del mismo usuario no se
    -- cuelan.
    if v_cobrar then
        select count(*)
          into v_sueltas
          from public.reservas r
          join public.clases c on c.id = r.clase_id
         where r.user_id = v_user_id
           and c.horario > now()
           and (r.cobrar or r.status = 'espera');

        if v_sueltas >= 10 then
            raise exception 'Has alcanzado el máximo de 10 clases sueltas reservadas. Renueva tu bono para seguir reservando.'
                using errcode = 'P0001';
        end if;
    end if;

    perform 1
       from public.reservas
      where clase_id = p_clase_id
        for update;

    select count(*) filter (where status = 'confirmada'),
           count(*) filter (where status = 'espera')
      into v_confirmadas, v_esperas
      from public.reservas
     where clase_id = p_clase_id;

    if v_confirmadas < v_aforo then
        insert into public.reservas (clase_id, user_id, status, posicion, cobrar)
        values (p_clase_id, v_user_id, 'confirmada', null, v_cobrar);

        if not v_cobrar then
            update public.profiles
               set saldo_clases = saldo_clases - 1
             where id = v_user_id
            returning saldo_clases into v_saldo;
        end if;

        return jsonb_build_object(
            'status', 'confirmada',
            'posicion', null,
            'saldo_resultante', v_saldo,
            'cobrar', v_cobrar
        );
    end if;

    if v_esperas >= 20 then
        raise exception 'La lista de espera está completa'
            using errcode = 'P0001';
    end if;

    v_posicion := v_esperas + 1;

    insert into public.reservas (clase_id, user_id, status, posicion, cobrar)
    values (p_clase_id, v_user_id, 'espera', v_posicion, false);

    return jsonb_build_object(
        'status', 'espera',
        'posicion', v_posicion,
        'saldo_resultante', v_saldo,
        'cobrar', v_cobrar
    );
end;
$$;

grant execute on function public.reservar_clase(uuid) to authenticated;
