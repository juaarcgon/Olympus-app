-- Migration: 0030_apuntados_bono_agotado.sql
-- Feature: gym-management-app (Olympus)
--
-- La lista de apuntados indica al administrador cuándo a un usuario se le ha
-- agotado el bono.
--
-- bono_agotado = true (solo para el superadministrador) en la reserva
-- confirmada que se pagó con bono y es la ÚLTIMA clase de bono que tiene el
-- usuario, cuando su saldo ya es 0. Sirve para avisar de que hay que renovarle
-- el bono.
--
-- No marca la reserva para cobrar: esa clase ya está pagada con el bono. Las
-- reservas que haga después con el saldo a 0 son clases sueltas y siguen
-- saliendo como "cobrar" (es_suelto), sin cambios.
--
-- Cambia el tipo de retorno, así que se recrea la función (versión 0027).
-- =====================================================================

drop function if exists public.apuntados_clase(uuid);

create function public.apuntados_clase(p_clase_id uuid)
returns table (
    user_id       uuid,
    nombre        text,
    apellidos     text,
    status        text,
    posicion      int,
    es_suelto     boolean,
    bono_agotado  boolean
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
            and public.es_superadmin()) as es_suelto,
           (public.es_superadmin()
            and r.status = 'confirmada'
            and not r.cobrar
            and p.tipo_cliente = 'bono'
            and p.saldo_clases <= 0
            and r.id = (
                select r2.id
                  from public.reservas r2
                  join public.clases c2 on c2.id = r2.clase_id
                 where r2.user_id = r.user_id
                   and r2.status = 'confirmada'
                   and not r2.cobrar
                 order by c2.horario desc
                 limit 1
            )) as bono_agotado
      from public.reservas r
      join public.profiles p on p.id = r.user_id
     where r.clase_id = p_clase_id
       and auth.uid() is not null
     order by r.status, r.posicion nulls first, r.created_at;
$$;

revoke all on function public.apuntados_clase(uuid) from public, anon;
grant execute on function public.apuntados_clase(uuid) to authenticated;
