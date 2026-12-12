-- Migration: 0022_semaforo_cancelacion_y_clase_suelta.sql
-- Feature: gym-management-app (Olympus)
--
-- Tres mejoras:
--
-- 1. SEMÁFORO DEL CALENDARIO. `ocupacion_rango(desde, hasta)` devuelve, por
--    cada clase del rango, su horario, aforo y plazas confirmadas, sin
--    identidades. La app agrupa por día y pinta el punto verde / amarillo /
--    rojo.
--
-- 2. ANTELACIÓN DE CANCELACIÓN CONFIGURABLE. Tabla de una sola fila
--    `configuracion` con `cancelacion_minutos` (5 min a 24 h; por defecto 120,
--    que es lo que había fijo). Solo se cambia con la RPC
--    `actualizar_cancelacion_minutos` (superadministrador). `cancelar_reserva`
--    lee ese valor en lugar del "2 horas" fijo.
--
-- 3. SOCIOS "POR CLASE" (clase suelta). `profiles.tipo_cliente` vale 'bono'
--    (por defecto) o 'suelto'. Un socio suelto puede reservar sin saldo: no se
--    le descuenta ni se le reembolsa nada, y la lista de espera lo promociona
--    sin mirar el saldo. El superadministrador lo cambia con
--    `establecer_tipo_cliente` y ve quién es suelto en `apuntados_clase`
--    (campo `es_suelto`, siempre false para los demás usuarios) para cobrarle
--    la clase en mano.
--
-- Se redefinen `reservar_clase` (versión de 0020), `cancelar_reserva`
-- (versión de 0013) y `liberar_reservas_usuario` (versión de 0017). La
-- promoción desde la lista de espera pasa a una función interna común,
-- `promocionar_espera`.
--
-- IMPORTANTE: no eliminar los `set_config('app.bono_operacion', ...)`. Sin esa
-- marca el trigger `profiles_proteger_columnas` rechaza los cambios de saldo.

-- =====================================================================
-- 3a. Columna tipo_cliente
-- =====================================================================
alter table public.profiles
    add column if not exists tipo_cliente text not null default 'bono';

alter table public.profiles
    drop constraint if exists profiles_tipo_cliente_check;
alter table public.profiles
    add constraint profiles_tipo_cliente_check
    check (tipo_cliente in ('bono', 'suelto'));

-- El trigger de inmutabilidad (versión 0010) protege también tipo_cliente:
-- un usuario no puede hacerse "suelto" con un UPDATE directo.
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

    return new;
end;
$$;

-- =====================================================================
-- 3b. establecer_tipo_cliente (superadministrador)
-- =====================================================================
create or replace function public.establecer_tipo_cliente(
    target_user_id uuid,
    p_tipo text
)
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

    if p_tipo not in ('bono', 'suelto') then
        raise exception 'Tipo de cliente no válido'
            using errcode = '22023';
    end if;

    perform set_config('app.bono_operacion', 'on', true);

    update public.profiles
       set tipo_cliente = p_tipo
     where id = target_user_id;

    if not found then
        raise exception 'Usuario no encontrado'
            using errcode = 'P0002';
    end if;
end;
$$;

revoke all on function public.establecer_tipo_cliente(uuid, text) from public, anon;
grant execute on function public.establecer_tipo_cliente(uuid, text) to authenticated;

-- =====================================================================
-- 2a. Configuración global (una sola fila)
-- =====================================================================
create table if not exists public.configuracion (
    id                  boolean     primary key default true check (id),
    cancelacion_minutos int         not null default 120
                                    check (cancelacion_minutos between 5 and 1440),
    updated_at          timestamptz not null default now()
);

insert into public.configuracion (id) values (true)
on conflict (id) do nothing;

alter table public.configuracion enable row level security;

-- Lectura para cualquier usuario autenticado (la app necesita el valor para
-- avisar antes de cancelar). Sin políticas de escritura: solo la RPC cambia.
drop policy if exists configuracion_select_autenticados on public.configuracion;
create policy configuracion_select_autenticados
    on public.configuracion
    for select
    to authenticated
    using (true);

create or replace function public.actualizar_cancelacion_minutos(p_minutos int)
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

    if p_minutos is null or p_minutos < 5 or p_minutos > 1440 then
        raise exception 'La antelación debe estar entre 5 minutos y 24 horas'
            using errcode = '22003';
    end if;

    update public.configuracion
       set cancelacion_minutos = p_minutos,
           updated_at = now()
     where id = true;
end;
$$;

revoke all on function public.actualizar_cancelacion_minutos(int) from public, anon;
grant execute on function public.actualizar_cancelacion_minutos(int) to authenticated;

-- =====================================================================
-- 1. Semáforo: ocupación por clase en un rango (sin identidades)
-- =====================================================================
create or replace function public.ocupacion_rango(
    p_desde timestamptz,
    p_hasta timestamptz
)
returns table (
    horario     timestamptz,
    aforo       int,
    confirmadas int
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select c.horario,
           c.aforo,
           (count(r.id) filter (where r.status = 'confirmada'))::int
      from public.clases c
      left join public.reservas r on r.clase_id = c.id
     where auth.uid() is not null
       and c.horario >= p_desde
       and c.horario <= p_hasta
     group by c.id, c.horario, c.aforo
     order by c.horario;
$$;

revoke all on function public.ocupacion_rango(timestamptz, timestamptz) from public, anon;
grant execute on function public.ocupacion_rango(timestamptz, timestamptz) to authenticated;

-- =====================================================================
-- apuntados_clase: añade es_suelto (solo true si quien pregunta es
-- superadministrador). Cambia el tipo de retorno, así que hay que recrearla.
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
           (p.tipo_cliente = 'suelto' and public.es_superadmin()) as es_suelto
      from public.reservas r
      join public.profiles p on p.id = r.user_id
     where r.clase_id = p_clase_id
       and auth.uid() is not null
     order by r.status, r.posicion nulls first, r.created_at;
$$;

revoke all on function public.apuntados_clase(uuid) from public, anon;
grant execute on function public.apuntados_clase(uuid) to authenticated;

-- =====================================================================
-- Interna: promociona al primero de la lista de espera que pueda entrar
-- (socio suelto, o con saldo > 0 en cuyo caso se le descuenta 1 clase).
-- Devuelve su id, o null si nadie es elegible. Renumera la cola si promociona.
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
    v_promocionado uuid := null;
begin
    perform set_config('app.bono_operacion', 'on', true);

    for v_candidato in
        select r.user_id
          from public.reservas r
         where r.clase_id = p_clase_id
           and r.status = 'espera'
         order by r.posicion, r.created_at
           for update of r
    loop
        select saldo_clases, tipo_cliente
          into v_saldo, v_tipo
          from public.profiles
         where id = v_candidato
           for update;

        if v_tipo = 'suelto' or v_saldo > 0 then
            update public.reservas
               set status = 'confirmada',
                   posicion = null
             where clase_id = p_clase_id
               and user_id = v_candidato;

            if v_tipo <> 'suelto' then
                update public.profiles
                   set saldo_clases = saldo_clases - 1
                 where id = v_candidato;
            end if;

            v_promocionado := v_candidato;
            exit;
        end if;
    end loop;

    if v_promocionado is not null then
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
    end if;

    return v_promocionado;
end;
$$;

-- Solo la usan otras funciones: ningún cliente puede llamarla.
revoke all on function public.promocionar_espera(uuid) from public, anon, authenticated;

-- =====================================================================
-- reservar_clase: el socio suelto no necesita saldo ni se le descuenta.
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

    -- Solo los socios con bono necesitan saldo (Req 8.4).
    if v_tipo = 'bono' and v_saldo <= 0 then
        raise exception 'No quedan clases disponibles en tu bono'
            using errcode = 'P0001';
    end if;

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
        insert into public.reservas (clase_id, user_id, status, posicion)
        values (p_clase_id, v_user_id, 'confirmada', null);

        if v_tipo = 'bono' then
            update public.profiles
               set saldo_clases = saldo_clases - 1
             where id = v_user_id
            returning saldo_clases into v_saldo;
        end if;

        return jsonb_build_object(
            'status', 'confirmada',
            'posicion', null,
            'saldo_resultante', v_saldo
        );
    end if;

    if v_esperas >= 20 then
        raise exception 'La lista de espera está completa'
            using errcode = 'P0001';
    end if;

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

-- =====================================================================
-- cancelar_reserva: antelación configurable y socios sueltos sin reembolso.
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
    v_horario        timestamptz;
    v_tipo           text;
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

    select status
      into v_status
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

    select tipo_cliente
      into v_tipo
      from public.profiles
     where id = v_user_id;

    select cancelacion_minutos
      into v_minutos
      from public.configuracion
     where id = true;
    v_minutos := coalesce(v_minutos, 120);

    delete from public.reservas
     where clase_id = p_clase_id
       and user_id = v_user_id;

    -- Reembolso solo con bono y con la antelación que fija el administrador.
    if v_tipo = 'bono'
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

-- =====================================================================
-- liberar_reservas_usuario (borrado de cuenta): usa la promoción común.
-- =====================================================================
create or replace function public.liberar_reservas_usuario(p_user uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_clases uuid[];
    v_clase  uuid;
    v_status text;
begin
    perform set_config('app.bono_operacion', 'on', true);

    select array_agg(r.clase_id)
      into v_clases
      from public.reservas r
      join public.clases c on c.id = r.clase_id
     where r.user_id = p_user
       and c.horario > now();

    if v_clases is null then
        return;
    end if;

    foreach v_clase in array v_clases loop
        select status
          into v_status
          from public.reservas
         where clase_id = v_clase
           and user_id = p_user
           for update;

        delete from public.reservas
         where clase_id = v_clase
           and user_id = p_user;

        if v_status = 'confirmada' then
            perform public.promocionar_espera(v_clase);
        end if;

        with ordenadas as (
            select id,
                   row_number() over (order by posicion, created_at) as nueva_pos
              from public.reservas
             where clase_id = v_clase
               and status = 'espera'
        )
        update public.reservas r
           set posicion = o.nueva_pos
          from ordenadas o
         where r.id = o.id;
    end loop;
end;
$$;

revoke all on function public.liberar_reservas_usuario(uuid) from public, anon, authenticated;
