-- Migration: 0028_bono_cubre_clases_sueltas.sql
-- Feature: gym-management-app (Olympus)
--
-- Al activar un bono, las clases sueltas que el usuario ya tenía reservadas
-- (y que todavía no han empezado) pasan a pagarse con el bono.
--
--   * aplicar_bono_a_sueltas(user): recorre sus reservas confirmadas marcadas
--     para cobrar, de las clases futuras, de la más próxima a la más lejana. A
--     cada una le quita la marca de cobro y descuenta 1 del saldo, mientras
--     quede saldo. Si tiene más sueltas que saldo, las últimas siguen a cobrar.
--     Las clases ya pasadas no se tocan.
--   * La llaman restablecer_bono y ajustar_bono (cuando el saldo queda > 0).
--   * sueltas_por_usuario(): para el administrador, cuántas clases sueltas
--     tiene cada usuario (próximas y en total).
--
-- Solo cambia lo que se ejecuta a partir de ahora: las reservas que ya
-- estén marcadas para cobrar de usuarios que ya tienen bono no se convierten
-- hasta que se les vuelva a activar o ajustar el bono.
--
-- IMPORTANTE: no eliminar los `set_config('app.bono_operacion', ...)`.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Convertir las clases sueltas futuras en clases de bono
-- ---------------------------------------------------------------------
create or replace function public.aplicar_bono_a_sueltas(p_user uuid)
returns int
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_saldo  int;
    v_tipo   text;
    v_caduca date;
    v_n      int := 0;
    v_id     uuid;
begin
    perform set_config('app.bono_operacion', 'on', true);

    select saldo_clases, tipo_cliente, bono_caduca_el
      into v_saldo, v_tipo, v_caduca
      from public.profiles
     where id = p_user
       for update;

    if not found
       or v_tipo = 'suelto'
       or v_saldo <= 0
       or public.bono_caducado(v_caduca) then
        return 0;
    end if;

    for v_id in
        select r.id
          from public.reservas r
          join public.clases c on c.id = r.clase_id
         where r.user_id = p_user
           and r.status = 'confirmada'
           and r.cobrar
           and c.horario > now()
         order by c.horario
         limit v_saldo
           for update of r
    loop
        update public.reservas set cobrar = false where id = v_id;
        v_n := v_n + 1;
    end loop;

    if v_n > 0 then
        update public.profiles
           set saldo_clases = saldo_clases - v_n
         where id = p_user;
    end if;

    return v_n;
end;
$$;

revoke all on function public.aplicar_bono_a_sueltas(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 2. restablecer_bono / ajustar_bono (versión 0027 + conversión)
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

    perform public.aplicar_bono_a_sueltas(target_user_id);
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

    if valor > 0 then
        perform public.aplicar_bono_a_sueltas(target_user_id);
    end if;
end;
$$;

grant execute on function public.restablecer_bono(uuid) to authenticated;
grant execute on function public.ajustar_bono(uuid, int) to authenticated;

-- ---------------------------------------------------------------------
-- 3. Clases sueltas por usuario (solo superadministrador)
-- ---------------------------------------------------------------------
create or replace function public.sueltas_por_usuario()
returns table (
    user_id  uuid,
    proximas int,
    total    int
)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
    select r.user_id,
           (count(*) filter (where c.horario > now()))::int as proximas,
           count(*)::int as total
      from public.reservas r
      join public.clases c on c.id = r.clase_id
     where public.es_superadmin()
       and r.status = 'confirmada'
       and r.cobrar
     group by r.user_id;
$$;

revoke all on function public.sueltas_por_usuario() from public, anon;
grant execute on function public.sueltas_por_usuario() to authenticated;
