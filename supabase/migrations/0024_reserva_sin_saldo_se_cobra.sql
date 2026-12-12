-- Migration: 0024_reserva_sin_saldo_se_cobra.sql
-- Feature: gym-management-app (Olympus)
--
-- Un socio con bono y saldo 0 ya puede reservar: esa clase no descuenta nada
-- del bono y queda marcada para que el administrador se la cobre aparte, igual
-- que a los clientes "por clase".
--
-- * `reservas.cobrar` (boolean): true cuando la plaza NO se ha pagado con el
--   bono (cliente suelto o bono sin saldo). Se fija al reservar, o al ser
--   promocionado desde la lista de espera.
-- * Al cancelar, solo se reembolsa la clase si la reserva se pagó con bono
--   (cobrar = false) y con la antelación que fije el administrador.
-- * `apuntados_clase.es_suelto` pasa a ser true para el superadministrador
--   cuando la reserva está marcada para cobrar (la app lo pinta en naranja).
--
-- Se redefinen `reservar_clase`, `cancelar_reserva`, `promocionar_espera` y
-- `apuntados_clase` partiendo de la migración 0022.
--
-- IMPORTANTE: no eliminar los `set_config('app.bono_operacion', ...)`.

alter table public.reservas
    add column if not exists cobrar boolean not null default false;

-- Reservas ya existentes de clientes sueltos: se marcan para cobrar.
update public.reservas r
   set cobrar = true
  from public.profiles p
 where p.id = r.user_id
   and p.tipo_cliente = 'suelto'
   and r.cobrar = false;

-- =====================================================================
-- apuntados_clase: es_suelto = hay que cobrar esta plaza (solo superadmin).
-- =====================================================================
drop function if exists public.apuntados_clase(uuid);

create function public.apuntados_clase(p_clase_id uuid)
returns table (
    user_id   uuid,
    nombre    text,
    apellidos text,
    status    text,
    posicion  int,
    es_suelto boolean
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select r.user_id,
           p.nombre,
           p.apellidos,
           r.status,
           r.posicion,
           ((r.cobrar or (r.status = 'espera' and p.tipo_cliente = 'suelto')
             or (r.status = 'espera' and p.saldo_clases <= 0))
            and public.es_superadmin()) as es_suelto
      from public.reservas r
      join public.profiles p on p.id = r.user_id
     where r.clase_id = p_clase_id
       and auth.uid() is not null
     order by r.status, r.posicion nulls first, r.created_at;
$$;

revoke all on function public.apuntados_clase(uuid) from public, anon;
grant execute on function public.apuntados_clase(uuid) to authenticated;

-- =====================================================================
-- promocionar_espera: entra el primero de la cola. Si es suelto o no tiene
-- saldo, la plaza se marca para cobrar; si tiene saldo, se le descuenta 1.
-- =====================================================================
create or replace function public.promocionar_espera(p_clase_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_candidato    uuid;
    v_saldo        int;
    v_tipo         text;
    v_cobrar       boolean;
begin
    perform set_config('app.bono_operacion', 'on', true);

    select r.user_id
      into v_candidato
      from public.reservas r
     where r.clase_id = p_clase_id
       and r.status = 'espera'
     order by r.posicion, r.created_at
     limit 1
       for update of r;

    if v_candidato is null then
        return null;
    end if;

    select saldo_clases, tipo_cliente
      into v_saldo, v_tipo
      from public.profiles
     where id = v_candidato
       for update;

    v_cobrar := (v_tipo = 'suelto' or v_saldo <= 0);

    update public.reservas
       set status = 'confirmada',
           posicion = null,
           cobrar = v_cobrar
     where clase_id = p_clase_id
       and user_id = v_candidato;

    if not v_cobrar then
        update public.profiles
           set saldo_clases = saldo_clases - 1
         where id = v_candidato;
    end if;

    with ordenadas as (
        select id,
               row_number() over (order by posicion, created_at) as nueva_pos
          from public.reservas
         where clase_id = p_clase_id
           and status = 'espera'
    )
    update public.reservas r
       set posicion = o.nueva_pos
      from ordenadas o
     where r.id = o.id;

    return v_candidato;
end;
$$;

revoke all on function public.promocionar_espera(uuid) from public, anon, authenticated;

-- =====================================================================
-- reservar_clase: sin saldo ya no se rechaza; la plaza se marca para cobrar.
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
    v_cobrar       boolean;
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

    select saldo_clases, tipo_cliente
      into v_saldo, v_tipo
      from public.profiles
     where id = v_user_id
       for update;

    if not found then
        raise exception 'Usuario no encontrado'
            using errcode = 'P0002';
    end if;

    -- Se paga con bono solo si es socio de bono y le queda saldo; en otro caso
    -- la clase se cobra aparte.
    v_cobrar := (v_tipo = 'suelto' or v_saldo <= 0);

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

-- =====================================================================
-- cancelar_reserva: reembolso solo si la plaza se pagó con bono.
-- =====================================================================
create or replace function public.cancelar_reserva(p_clase_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_user_id        uuid;
    v_status         text;
    v_cobrar         boolean;
    v_horario        timestamptz;
    v_minutos        int;
    v_hubo_reembolso boolean := false;
    v_promocionado   uuid;
begin
    v_user_id := auth.uid();
    if v_user_id is null then
        raise exception 'No autenticado: se requiere una sesion activa'
            using errcode = '42501';
    end if;

    perform set_config('app.bono_operacion', 'on', true);

    select horario
      into v_horario
      from public.clases
     where id = p_clase_id;

    if v_horario is not null and v_horario <= now() then
        raise exception 'No se puede cancelar una clase que ya ha empezado'
            using errcode = 'P0001';
    end if;

    select status, cobrar
      into v_status, v_cobrar
      from public.reservas
     where clase_id = p_clase_id
       and user_id = v_user_id
       for update;

    if not found then
        raise exception 'No tienes reserva en esta clase'
            using errcode = 'P0002';
    end if;

    if v_status = 'espera' then
        delete from public.reservas
         where clase_id = p_clase_id
           and user_id = v_user_id;

        with ordenadas as (
            select id,
                   row_number() over (order by posicion, created_at) as nueva_pos
              from public.reservas
             where clase_id = p_clase_id
               and status = 'espera'
        )
        update public.reservas r
           set posicion = o.nueva_pos
          from ordenadas o
         where r.id = o.id;

        return jsonb_build_object(
            'libero_plaza', false,
            'hubo_reembolso', false,
            'promocionado', null,
            'saldo_resultante', null
        );
    end if;

    select cancelacion_minutos
      into v_minutos
      from public.configuracion
     where id = true;
    v_minutos := coalesce(v_minutos, 120);

    delete from public.reservas
     where clase_id = p_clase_id
       and user_id = v_user_id;

    if not v_cobrar
       and v_horario is not null
       and (v_horario - now()) >= make_interval(mins => v_minutos) then
        update public.profiles
           set saldo_clases = least(saldo_clases + 1, 10)
         where id = v_user_id;
        v_hubo_reembolso := true;
    end if;

    v_promocionado := public.promocionar_espera(p_clase_id);

    return jsonb_build_object(
        'libero_plaza', true,
        'hubo_reembolso', v_hubo_reembolso,
        'promocionado', v_promocionado,
        'saldo_resultante', null
    );
end;
$$;

grant execute on function public.cancelar_reserva(uuid) to authenticated;
