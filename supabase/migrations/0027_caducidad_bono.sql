-- Migration: 0027_caducidad_bono.sql
-- Feature: gym-management-app (Olympus)
--
-- Caducidad de los bonos.
--
--   * profiles.bono_caduca_el (date): ULTIMO día en que el bono se puede usar
--     (hora de España). Null = sin caducidad. Pasado ese día el saldo no se
--     puede gastar: la reserva se marca para cobrar, como si no hubiera saldo.
--   * configuracion.bono_caducidad_meses / bono_caducidad_dias: duración que el
--     administrador puede ajustar. Por defecto 1 mes y 7 días.
--   * La fecha se fija al activar el bono (restablecer_bono) y al ajustarlo
--     desde 0 o desde un bono caducado (ajustar_bono). Ajustar un bono vigente
--     NO amplía su caducidad. Cambiar la duración solo afecta a bonos que se
--     activen a partir de ese momento.
--   * Los bonos que ya tienen saldo > 0 reciben la caducidad por defecto
--     contada desde hoy (así no caducan de golpe al aplicar la migración).
--
-- IMPORTANTE: no eliminar los `set_config('app.bono_operacion', ...)`.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Columnas
-- ---------------------------------------------------------------------
alter table public.profiles
    add column if not exists bono_caduca_el date;

alter table public.configuracion
    add column if not exists bono_caducidad_meses int not null default 1
        check (bono_caducidad_meses between 0 and 24),
    add column if not exists bono_caducidad_dias int not null default 7
        check (bono_caducidad_dias between 0 and 365);

alter table public.configuracion
    drop constraint if exists configuracion_bono_caducidad_positiva;
alter table public.configuracion
    add constraint configuracion_bono_caducidad_positiva
    check (bono_caducidad_meses + bono_caducidad_dias > 0);

-- ---------------------------------------------------------------------
-- 2. Auxiliares
-- ---------------------------------------------------------------------
-- Último día de validez de un bono que se activa hoy.
create or replace function public.bono_nueva_caducidad()
returns date
language sql
stable
set search_path = public, pg_temp
as $$
    select ((now() at time zone 'Europe/Madrid')::date
            + make_interval(months => c.bono_caducidad_meses,
                            days   => c.bono_caducidad_dias))::date
      from public.configuracion c
     where c.id = true;
$$;

-- true si la fecha de caducidad ya ha pasado (hora de España).
create or replace function public.bono_caducado(p_fecha date)
returns boolean
language sql
stable
set search_path = public, pg_temp
as $$
    select p_fecha is not null
       and p_fecha < (now() at time zone 'Europe/Madrid')::date;
$$;

revoke all on function public.bono_nueva_caducidad() from public, anon;
revoke all on function public.bono_caducado(date) from public, anon;
grant execute on function public.bono_nueva_caducidad() to authenticated;
grant execute on function public.bono_caducado(date) to authenticated;

-- Bonos existentes con saldo: caducidad por defecto contada desde hoy.
select set_config('app.bono_operacion', 'on', false);

update public.profiles
   set bono_caduca_el = public.bono_nueva_caducidad()
 where tipo_cliente = 'bono'
   and saldo_clases > 0
   and bono_caduca_el is null;

select set_config('app.bono_operacion', 'off', false);

-- ---------------------------------------------------------------------
-- 3. Ajuste de la duración (superadministrador)
-- ---------------------------------------------------------------------
create or replace function public.actualizar_caducidad_bono(p_meses int, p_dias int)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if not public.es_superadmin() then
        raise exception 'No autorizado: se requiere rol de superadministrador'
            using errcode = '42501';
    end if;

    if p_meses is null or p_dias is null
       or p_meses < 0 or p_meses > 24
       or p_dias < 0 or p_dias > 365
       or (p_meses + p_dias) = 0 then
        raise exception 'La caducidad debe ser de entre 1 día y 24 meses'
            using errcode = '22003';
    end if;

    update public.configuracion
       set bono_caducidad_meses = p_meses,
           bono_caducidad_dias = p_dias,
           updated_at = now()
     where id = true;
end;
$$;

revoke all on function public.actualizar_caducidad_bono(int, int) from public, anon;
grant execute on function public.actualizar_caducidad_bono(int, int) to authenticated;

-- ---------------------------------------------------------------------
-- 4. Trigger de protección (versión 0022 + bono_caduca_el)
-- ---------------------------------------------------------------------
create or replace function public.profiles_proteger_columnas()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if current_setting('app.bono_operacion', true) = 'on' then
        return new;
    end if;

    if public.es_superadmin() then
        return new;
    end if;

    if new.saldo_clases is distinct from old.saldo_clases then
        raise exception 'No autorizado: el saldo de clases solo se modifica mediante operaciones del sistema'
            using errcode = '42501';
    end if;

    if new.estado is distinct from old.estado then
        raise exception 'No autorizado: el estado de la cuenta solo lo modifica un superadministrador'
            using errcode = '42501';
    end if;

    if new.rol is distinct from old.rol then
        raise exception 'No autorizado: el rol solo lo modifica un superadministrador'
            using errcode = '42501';
    end if;

    if new.tipo_cliente is distinct from old.tipo_cliente then
        raise exception 'No autorizado: el tipo de cliente solo lo modifica un superadministrador'
            using errcode = '42501';
    end if;

    if new.bono_caduca_el is distinct from old.bono_caduca_el then
        raise exception 'No autorizado: la caducidad del bono solo la modifica un superadministrador'
            using errcode = '42501';
    end if;

    return new;
end;
$$;

-- ---------------------------------------------------------------------
-- 5. restablecer_bono / ajustar_bono (versión 0023 + caducidad)
-- ---------------------------------------------------------------------
create or replace function public.restablecer_bono(target_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if not public.es_superadmin() then
        raise exception 'No autorizado: se requiere rol de superadministrador'
            using errcode = '42501';
    end if;

    perform set_config('app.bono_operacion', 'on', true);

    update public.profiles
       set saldo_clases = 10,
           tipo_cliente = 'bono',
           bono_caduca_el = public.bono_nueva_caducidad()
     where id = target_user_id;

    if not found then
        raise exception 'Usuario no encontrado'
            using errcode = 'P0002';
    end if;
end;
$$;

create or replace function public.ajustar_bono(target_user_id uuid, valor int)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    if not public.es_superadmin() then
        raise exception 'No autorizado: se requiere rol de superadministrador'
            using errcode = '42501';
    end if;

    if valor < 0 or valor > 10 then
        raise exception 'El valor del bono debe estar entre 0 y 10'
            using errcode = '22003';
    end if;

    perform set_config('app.bono_operacion', 'on', true);

    -- La caducidad solo se renueva si el bono estaba vacío, sin fecha o
    -- caducado; corregir el saldo de un bono vigente no la amplía.
    update public.profiles
       set saldo_clases = valor,
           tipo_cliente = case when valor > 0 then 'bono' else tipo_cliente end,
           bono_caduca_el = case
               when valor > 0
                and (saldo_clases <= 0
                     or bono_caduca_el is null
                     or public.bono_caducado(bono_caduca_el))
               then public.bono_nueva_caducidad()
               else bono_caduca_el
           end
     where id = target_user_id;

    if not found then
        raise exception 'Usuario no encontrado'
            using errcode = 'P0002';
    end if;
end;
$$;

grant execute on function public.restablecer_bono(uuid) to authenticated;
grant execute on function public.ajustar_bono(uuid, int) to authenticated;

-- ---------------------------------------------------------------------
-- 6. promocionar_espera (versión 0024): bono caducado = se cobra
-- ---------------------------------------------------------------------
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
    v_caduca       date;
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

    select saldo_clases, tipo_cliente, bono_caduca_el
      into v_saldo, v_tipo, v_caduca
      from public.profiles
     where id = v_candidato
       for update;

    v_cobrar := (v_tipo = 'suelto' or v_saldo <= 0
                 or public.bono_caducado(v_caduca));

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

-- ---------------------------------------------------------------------
-- 7. reservar_clase (versión 0024): bono caducado = se cobra
-- ---------------------------------------------------------------------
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

-- ---------------------------------------------------------------------
-- 8. apuntados_clase (versión 0024): en espera con bono caducado = cobrar
-- ---------------------------------------------------------------------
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
             or (r.status = 'espera' and p.saldo_clases <= 0)
             or (r.status = 'espera' and public.bono_caducado(p.bono_caduca_el)))
            and public.es_superadmin()) as es_suelto
      from public.reservas r
      join public.profiles p on p.id = r.user_id
     where r.clase_id = p_clase_id
       and auth.uid() is not null
     order by r.status, r.posicion nulls first, r.created_at;
$$;

revoke all on function public.apuntados_clase(uuid) from public, anon;
grant execute on function public.apuntados_clase(uuid) to authenticated;
