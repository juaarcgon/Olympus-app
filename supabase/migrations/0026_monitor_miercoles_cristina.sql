-- Migration: 0026_monitor_miercoles_cristina.sql
-- Feature: gym-management-app (Olympus)
--
-- Los miércoles pasan a ser con la monitora Cristina (el resto de días sigue
-- con Vidal).
--
--   * Se redefine generar_clases_automaticas() (versión de 0025) para que las
--     clases de los miércoles se creen con monitor 'Cristina'.
--   * Las clases de miércoles futuras que ya existen con monitor 'Vidal' se
--     actualizan a 'Cristina'. Las pasadas y las que el administrador haya
--     editado a mano (otro monitor) no se tocan.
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
    v_monitor text;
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
            v_monitor := 'Vidal';
            v_horas := array['18:00', '19:00', '20:00', '21:00']::time[];
            if v_dow in (2, 4) then
                -- martes y jueves: 09:15 y 10:15
                v_horas := array['09:15'::time, '10:15'::time] || v_horas;
            elsif v_dow = 3 then
                v_horas := array['17:00'::time] || v_horas;   -- miércoles
                v_monitor := 'Cristina';
            end if;

            foreach v_hora in array v_horas loop
                v_horario := (v_dia + v_hora) at time zone 'Europe/Madrid';
                -- Si se ejecuta a media tarde, no crea las clases ya pasadas.
                continue when v_horario <= now();

                insert into public.clases (horario, aforo, monitor)
                values (v_horario, 10, v_monitor)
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
-- Clases de miércoles ya creadas
-- ---------------------------------------------------------------------
update public.clases
   set monitor = 'Cristina'
 where monitor = 'Vidal'
   and horario > now()
   and extract(isodow from (horario at time zone 'Europe/Madrid')) = 3;
