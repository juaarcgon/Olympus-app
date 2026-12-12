-- Migration: 0023_nuevos_usuarios_clase_suelta.sql
-- Feature: gym-management-app (Olympus)
--
-- Las cuentas que se registren a partir de ahora nacen como cliente "suelto"
-- (pueden reservar sin bono y el administrador les cobra la clase). Pasan a
-- cliente con bono cuando un administrador les activa el bono.
--
-- * El valor por defecto de `profiles.tipo_cliente` pasa a 'suelto'. Solo
--   afecta a filas nuevas: los usuarios que ya existen conservan su tipo
--   actual (todos 'bono').
-- * `restablecer_bono` (botón "Activar bono") deja al usuario como 'bono'.
-- * `ajustar_bono` con un valor mayor que 0 también lo deja como 'bono'.
-- * Con `establecer_tipo_cliente` el administrador puede volver a ponerlo
--   como 'suelto' en cualquier momento.

alter table public.profiles
    alter column tipo_cliente set default 'suelto';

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
           tipo_cliente = 'bono'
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

    update public.profiles
       set saldo_clases = valor,
           tipo_cliente = case when valor > 0 then 'bono' else tipo_cliente end
     where id = target_user_id;

    if not found then
        raise exception 'Usuario no encontrado'
            using errcode = 'P0002';
    end if;
end;
$$;

grant execute on function public.restablecer_bono(uuid) to authenticated;
grant execute on function public.ajustar_bono(uuid, int) to authenticated;
