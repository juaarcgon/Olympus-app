-- Migration: 0020_una_clase_por_dia.sql
-- Feature: gym-management-app (Olympus)
--
-- Una persona solo puede tener una entrada por día: una plaza confirmada o un
-- puesto en lista de espera, nunca dos clases el mismo día. El día se calcula
-- en hora de España (Europe/Madrid); la base de datos guarda los horarios en
-- UTC.
--
-- Se redefine `reservar_clase` partiendo de la versión vigente (0012) y se
-- añade la comprobación tras la de reserva duplicada. Al cancelar, la reserva
-- se borra, así que el socio puede volver a apuntarse a otra clase ese día.
-- Como nadie puede tener dos entradas el mismo día, la promoción automática de
-- la lista de espera (cancelar_reserva) no necesita cambios.
--
-- El error es de negocio (P0001) y la app ya muestra su mensaje tal cual, así
-- que no hace falta publicar una versión nueva.
--
-- IMPORTANTE: no eliminar el `set_config('app.bono_operacion', ...)` (ver 0012).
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
    v_confirmadas  int;
    v_esperas      int;
    v_posicion     int;
begin
    -- Usuario de la sesion: sin JWT no hay reserva posible (Req 7.3).
    v_user_id := auth.uid();
    if v_user_id is null then
        raise exception 'No autenticado: se requiere una sesion activa'
            using errcode = '42501';
    end if;

    -- Marca la operación del sistema para que el trigger permita tocar el bono
    -- (migración 0010).
    perform set_config('app.bono_operacion', 'on', true);

    -- Carga la Clase: aforo y horario. Si no existe, se informa como no
    -- encontrada.
    select aforo, horario
      into v_aforo, v_horario
      from public.clases
     where id = p_clase_id;

    if not found then
        raise exception 'Clase no encontrada'
            using errcode = 'P0002';
    end if;

    -- Nueva regla: no se puede reservar una Clase cuya hora ya ha llegado o
    -- pasado. La hora de inicio debe ser estrictamente futura.
    if v_horario <= now() then
        raise exception 'No se puede reservar una clase que ya ha empezado'
            using errcode = 'P0001';
    end if;

    -- Bloquea la fila de profile del usuario para serializar lecturas/escrituras
    -- de su saldo dentro de esta transaccion.
    select saldo_clases
      into v_saldo
      from public.profiles
     where id = v_user_id
       for update;

    if not found then
        raise exception 'Usuario no encontrado'
            using errcode = 'P0002';
    end if;

    -- Req 8.4: sin clases en el bono -> rechazo sin crear nada.
    if v_saldo <= 0 then
        raise exception 'No quedan clases disponibles en tu bono'
            using errcode = 'P0001';
    end if;

    -- Req 8.6: no se permiten reservas ni entradas de espera duplicadas.
    if exists (
        select 1
          from public.reservas
         where clase_id = p_clase_id
           and user_id = v_user_id
    ) then
        raise exception 'Ya existe una reserva para esta clase'
            using errcode = 'P0001';
    end if;

    -- Regla 0020: una sola entrada por persona y día (plaza confirmada o lista
    -- de espera). El día es el de España (Europe/Madrid): desde las 00:00 de
    -- la hora local cuenta como el día siguiente. Va después de bloquear la
    -- fila del perfil, así que dos reservas simultáneas del mismo usuario se
    -- serializan y no pueden saltarse la regla.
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

    -- Bloquea FOR UPDATE las reservas de esta Clase para contar de forma
    -- atomica y evitar la carrera por la ultima plaza libre.
    perform 1
       from public.reservas
      where clase_id = p_clase_id
        for update;

    select count(*) filter (where status = 'confirmada'),
           count(*) filter (where status = 'espera')
      into v_confirmadas, v_esperas
      from public.reservas
     where clase_id = p_clase_id;

    -- Req 8.3: hay aforo libre -> reserva confirmada y descuento de 1 clase.
    if v_confirmadas < v_aforo then
        insert into public.reservas (clase_id, user_id, status, posicion)
        values (p_clase_id, v_user_id, 'confirmada', null);

        update public.profiles
           set saldo_clases = saldo_clases - 1
         where id = v_user_id
        returning saldo_clases into v_saldo;

        return jsonb_build_object(
            'status', 'confirmada',
            'posicion', null,
            'saldo_resultante', v_saldo
        );
    end if;

    -- Aforo completo. Req 8.12: lista de espera llena (>= 20) -> rechazo.
    if v_esperas >= 20 then
        raise exception 'La lista de espera está completa'
            using errcode = 'P0001';
    end if;

    -- Req 8.5: aforo completo con hueco en espera -> al final (FIFO), sin
    -- modificar el saldo. La posicion es 1-indexada (puesto en la cola).
    v_posicion := v_esperas + 1;

    insert into public.reservas (clase_id, user_id, status, posicion)
    values (p_clase_id, v_user_id, 'espera', v_posicion);

    return jsonb_build_object(
        'status', 'espera',
        'posicion', v_posicion,
        'saldo_resultante', v_saldo
    );
end;
$$;

grant execute on function public.reservar_clase(uuid) to authenticated;
