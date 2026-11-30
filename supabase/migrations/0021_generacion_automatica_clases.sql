-- Migration: 0021_generacion_automatica_clases.sql
-- Feature: gym-management-app (Olympus)
--
-- Genera las clases del horario fijo sin intervención del administrador. Lo
-- que el administrador crea desde la app pasan a ser clases adicionales.
--
-- Horario fijo (todas las clases duran 1 hora, aforo 10, monitor Vidal):
--   * Lunes a viernes: 18:00, 19:00, 20:00 y 21:00 (la última acaba a las 22:00).
--   * Martes y jueves, además: 09:15 (acaba a las 10:15).
--   * Miércoles, además: 17:00 (acaba a las 18:00).
--   * Sábados, domingos y días cerrados (tabla dias_cerrados): sin clases.
--
-- Funcionamiento:
--   * generar_clases_automaticas() crea las clases desde hoy hasta el final del
--     mes que cae dentro de dos meses (siempre hay al menos dos meses
--     reservables). Las horas se interpretan en hora de España.
--   * Cada día se procesa UNA sola vez (tabla clases_dias_generados). Si el
--     administrador borra una clase o un día entero, no se vuelve a crear.
--   * Un índice único sobre clases.horario impide clases duplicadas a la misma
--     hora; la generación omite las horas que ya tienen clase.
--   * pg_cron la ejecuta cada noche.
--
-- Días cerrados: festivos nacionales y autonómicos de Andalucía que caen entre
-- semana (Decreto 101/2025 para 2026 y Decreto 84/2026 para 2027, BOJA). Los
-- festivos locales y las vacaciones se añaden insertando filas en
-- dias_cerrados. Un día cerrado que se añade después de haberse generado no
-- borra sus clases: hay que eliminarlas desde la app.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Días cerrados (festivos, vacaciones)
-- ---------------------------------------------------------------------
create table if not exists public.dias_cerrados (
    fecha  date primary key,
    motivo text not null
);

alter table public.dias_cerrados enable row level security;

drop policy if exists dias_cerrados_select on public.dias_cerrados;
create policy dias_cerrados_select on public.dias_cerrados
    for select to authenticated using (true);

drop policy if exists dias_cerrados_gestion on public.dias_cerrados;
create policy dias_cerrados_gestion on public.dias_cerrados
    for all to authenticated
    using (public.es_superadmin())
    with check (public.es_superadmin());

insert into public.dias_cerrados (fecha, motivo) values
    -- 2026 (Decreto 101/2025)
    ('2026-12-07', 'Día de la Constitución (trasladado)'),
    ('2026-12-08', 'Inmaculada Concepción'),
    ('2026-12-25', 'Navidad'),
    -- 2027 (Decreto 84/2026)
    ('2027-01-01', 'Año Nuevo'),
    ('2027-01-06', 'Epifanía del Señor'),
    ('2027-03-01', 'Día de Andalucía (trasladado)'),
    ('2027-03-25', 'Jueves Santo'),
    ('2027-03-26', 'Viernes Santo'),
    ('2027-08-16', 'Asunción de la Virgen (trasladado)'),
    ('2027-10-12', 'Fiesta Nacional de España'),
    ('2027-11-01', 'Todos los Santos'),
    ('2027-12-06', 'Día de la Constitución'),
    ('2027-12-08', 'Inmaculada Concepción')
on conflict (fecha) do nothing;

-- ---------------------------------------------------------------------
-- 2. Registro de días ya procesados por la generación automática
-- ---------------------------------------------------------------------
-- Sin políticas: solo lo usa la función (SECURITY DEFINER).
create table if not exists public.clases_dias_generados (
    fecha       date primary key,
    generado_at timestamptz not null default now()
);

alter table public.clases_dias_generados enable row level security;

-- ---------------------------------------------------------------------
-- 3. Una sola clase por hora
-- ---------------------------------------------------------------------
create unique index if not exists clases_horario_unico
    on public.clases (horario);

-- ---------------------------------------------------------------------
-- 4. Generación
-- ---------------------------------------------------------------------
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
                v_horas := array['09:15'::time] || v_horas;   -- martes y jueves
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

-- Solo la ejecuta pg_cron (y el propietario). Ningún usuario de la app.
revoke all on function public.generar_clases_automaticas(date) from public, anon, authenticated;

-- ---------------------------------------------------------------------
-- 5. Ejecución diaria (03:00 UTC = 04:00/05:00 en España)
-- ---------------------------------------------------------------------
create extension if not exists pg_cron;

select cron.schedule(
    'generar-clases-automaticas',
    '0 3 * * *',
    $cron$select public.generar_clases_automaticas()$cron$
);
