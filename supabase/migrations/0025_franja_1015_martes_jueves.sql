-- Migration: 0025_franja_1015_martes_jueves.sql
-- Feature: gym-management-app (Olympus)
--
-- Añade la franja de 10:15 a 11:15 los martes y jueves al horario fijo.
--
--   * Se redefine generar_clases_automaticas() (versión de 0021) para que
--     incluya las 10:15 los martes y jueves. Los días nuevos la reciben solos.
--   * Como la generación procesa cada día una sola vez, los días futuros que
--     ya estaban generados no la tendrían. Se rellenan aquí: martes y jueves
--     futuros, no cerrados, entre hoy y el final del periodo reservable.
--     Si ya existe una clase a esa hora no se duplica (índice único).
-- =====================================================================

create or replace function public.generar_clases_automaticas(p_hasta date default null)
returns int
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_hoy     date := (now() at time zone 'Europe/Madrid')::date;
    v_hasta   date := coalesce(
        p_hasta,
        (date_trunc('month', v_hoy + interval '2 months')
            + interval '1 month - 1 day')::date
    );
    v_dia     date;
    v_dow     int;
    v_horas   time[];
    v_hora    time;
    v_horario timestamptz;
    v_filas   int;
    v_creadas int := 0;
begin
    for v_dia in
        select d::date from generate_series(v_hoy, v_hasta, interval '1 day') d
    loop
        -- Cada día se procesa una sola vez: respeta lo que borre el admin.
        continue when exists (
            select 1 from public.clases_dias_generados where fecha = v_dia
        );

        v_dow := extract(isodow from v_dia)::int;  -- 1 = lunes ... 7 = domingo

        if v_dow between 1 and 5
           and not exists (select 1 from public.dias_cerrados where fecha = v_dia)
        then
            v_horas := array['18:00', '19:00', '20:00', '21:00']::time[];
            if v_dow in (2, 4) then
                -- martes y jueves: 09:15 y 10:15
                v_horas := array['09:15'::time, '10:15'::time] || v_horas;
            elsif v_dow = 3 then
                v_horas := array['17:00'::time] || v_horas;   -- miércoles
            end if;

            foreach v_hora in array v_horas loop
                v_horario := (v_dia + v_hora) at time zone 'Europe/Madrid';
                -- Si se ejecuta a media tarde, no crea las clases ya pasadas.
                continue when v_horario <= now();

                insert into public.clases (horario, aforo, monitor)
                values (v_horario, 10, 'Vidal')
                on conflict (horario) do nothing;

                get diagnostics v_filas = row_count;
                v_creadas := v_creadas + v_filas;
            end loop;
        end if;

        insert into public.clases_dias_generados (fecha) values (v_dia);
    end loop;

    return v_creadas;
end;
$$;

revoke all on function public.generar_clases_automaticas(date) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- Relleno de los días ya generados
-- ---------------------------------------------------------------------
insert into public.clases (horario, aforo, monitor)
select ((d::date + time '10:15') at time zone 'Europe/Madrid'), 10, 'Vidal'
  from generate_series(
           (now() at time zone 'Europe/Madrid')::date,
           (date_trunc('month', (now() at time zone 'Europe/Madrid')::date
                                + interval '2 months')
               + interval '1 month - 1 day')::date,
           interval '1 day'
       ) d
 where extract(isodow from d) in (2, 4)
   and not exists (select 1 from public.dias_cerrados c where c.fecha = d::date)
   and ((d::date + time '10:15') at time zone 'Europe/Madrid') > now()
on conflict (horario) do nothing;
