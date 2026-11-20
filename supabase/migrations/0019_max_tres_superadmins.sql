-- Migration: 0019_max_tres_superadmins.sql
--
-- Feature: gym-management-app (Olympus)
-- Sube el máximo de superadministradores de dos (2) a tres (3).
--
-- Solo cambia el límite de `conceder_superadmin` (migración 0005). El resto de
-- la función es idéntico: autorización de superadmin, idempotencia si el
-- objetivo ya es superadmin y bloqueo FOR UPDATE para que dos concesiones
-- simultáneas no superen el límite.
--
-- El límite lo aplica el backend, así que no requiere publicar una versión
-- nueva de la app: las versiones ya instaladas lo respetan en cuanto se aplica.
-- =====================================================================
create or replace function public.conceder_superadmin(target_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    total_superadmins int;
    rol_objetivo      text;
begin
    -- Autorizacion: solo un superadministrador puede conceder el rol (Req 5.4).
    if not public.es_superadmin() then
        raise exception 'No autorizado: se requiere rol de superadministrador'
            using errcode = '42501';
    end if;

    -- Comprueba que el usuario objetivo existe y bloquea su fila.
    select rol
      into rol_objetivo
      from public.profiles
     where id = target_user_id
       for update;

    if not found then
        raise exception 'Usuario no encontrado'
            using errcode = 'P0002';
    end if;

    -- Idempotente: si ya es superadmin no cuenta como nueva concesion.
    if rol_objetivo = 'superadmin' then
        return;
    end if;

    -- Serializa concesiones concurrentes antes de evaluar la invariante.
    perform 1
       from public.profiles
      where rol = 'superadmin'
        for update;

    select count(*)
      into total_superadmins
      from public.profiles
     where rol = 'superadmin';

    -- Invariante: maximo tres (3) superadministradores.
    if total_superadmins >= 3 then
        raise exception 'Se ha alcanzado el numero maximo de superadministradores'
            using errcode = 'P0001';
    end if;

    update public.profiles
       set rol = 'superadmin'
     where id = target_user_id;
end;
$$;

grant execute on function public.conceder_superadmin(uuid) to authenticated;
