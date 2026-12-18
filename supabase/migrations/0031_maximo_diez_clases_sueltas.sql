-- Migration: 0031_maximo_diez_clases_sueltas.sql
-- Feature: gym-management-app (Olympus)
--
-- Un usuario no puede tener más de 10 clases sueltas por reservar a la vez
-- (lo mismo que cabe en un bono). Una clase suelta es una reserva que se
-- cobra aparte: de un usuario sin bono, sin saldo o con el bono caducado.
--
-- Se cuentan las clases futuras con reserva confirmada para cobrar, y también
-- las que tiene en lista de espera, porque al entrar también serían sueltas.
-- Al cancelar o pasar la clase, deja de contar y puede volver a reservar.
--
-- Se redefine reservar_clase (versión 0029). No afecta a quien paga con bono
-- ni a las reservas que ya existan.
--
-- IMPORTANTE: no eliminar los `set_config('app.bono_operacion', ...)`.
-- =====================================================================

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
    v_saldo        int;
    v_tipo         text;
    v_caduca       date;
    v_cobrar       boolean;
    v_sueltas      int;
    v_confirmadas  int;
    v_esperas      int;
    v_posicion     int;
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

    -- Solo el mes en curso: las clases de meses posteriores se abren el día 1.
    if date_trunc('month', v_horario at time zone 'Europe/Madrid')
       > date_trunc('month', now() at time zone 'Europe/Madrid') then
        raise exception 'Las reservas de ese mes se abren el día 1'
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
