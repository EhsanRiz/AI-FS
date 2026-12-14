-- =============================================================================
-- v15: decision insights — full-history aggregates for the dashboard, plus a
--      flat visit export.
--
-- Why this exists. The dashboard's trend chart, its "issues reported" and
-- "data-quality flags" counts, and every team comparison were computed in the
-- browser from fs_activity, which returns only the latest 200 visits. Past 200
-- visits those numbers silently stop growing, and the weekly chart dated each
-- visit by when it *synced*, so a week of offline fieldwork uploaded on Monday
-- showed up as one spike in the wrong week. Neither is safe to make decisions
-- on. fs_insights aggregates server-side over every visit, dated by when the
-- fieldwork happened.
--
-- Fieldwork date = least(coalesce(started_at, submitted_at, synced_at),
-- synced_at): the phone's own clock, but never later than the moment the
-- server received the visit (a phone with a clock set in the future cannot
-- push a visit into next week). Weeks are Monday-start in Lesotho time.
--
-- A visit is "flagged" for data quality when it has no GPS, its GPS is more
-- than 500 m from the site, or any soil reading is outside the plausible range
-- (the same ranges fs_activity uses).
--
-- Both functions are read-only and limited to monitoring roles (manager,
-- viewer) via fs_guard_monitor. The app degrades gracefully if this file has
-- not been applied yet: it falls back to its old client-side estimates and
-- says so on screen.
--
-- Apply after schema_v14_departure_alerts.sql (see REBUILD.md run order).
--
-- Applied to project AI-FS on 2026-12-14 as migration fs_v15_insights.
-- =============================================================================

begin;

-- fieldwork-date lookups and per-supervisor scans
create index if not exists fs_visits_supervisor_idx on fs_visits (supervisor_id);
create index if not exists fs_visits_site_idx       on fs_visits (site_id);

create or replace function fs_visit_flags()
returns table (visit_id uuid, fieldwork_at timestamptz, readings_count bigint,
               out_of_range bigint, photos bigint, flagged boolean)
language sql stable security definer set search_path = public, extensions as $$
  select v.id,
         least(coalesce(v.started_at, v.submitted_at, v.synced_at), v.synced_at),
         coalesce(r.readings_count, 0),
         coalesce(r.out_of_range, 0),
         coalesce(p.photos, 0),
         (v.gps_lat is null
          or coalesce(v.distance_from_site_m, 0) > 500
          or coalesce(r.out_of_range, 0) > 0)
  from fs_visits v
  left join (
    select r.visit_id,
           count(*) filter (where r.value is not null) as readings_count,
           count(*) filter (where r.value is not null and (
             (r.parameter = 'moisture'    and (r.value < 0   or r.value > 100)) or
             (r.parameter = 'ph'          and (r.value < 3   or r.value > 10))  or
             (r.parameter = 'ec'          and (r.value < 0   or r.value > 20000)) or
             (r.parameter = 'temperature' and (r.value < -5  or r.value > 60)) or
             (r.parameter in ('n','p','k') and (r.value < 0  or r.value > 3000))
           )) as out_of_range
    from fs_readings r group by r.visit_id
  ) r on r.visit_id = v.id
  left join (
    select p.visit_id, count(*) as photos from fs_photos p group by p.visit_id
  ) p on p.visit_id = v.id
$$;
revoke execute on function fs_visit_flags() from public, anon, authenticated;

create or replace function fs_insights(p_token text, p_weeks int default 12)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_sup   fs_supervisors;
  v_weeks int := greatest(4, least(coalesce(p_weeks, 12), 52));
  v_now   timestamptz := now();
  v_this_week date := date_trunc('week', (now() at time zone 'Africa/Maseru'))::date;
begin
  v_sup := fs_auth(p_token);
  perform fs_guard_monitor(v_sup.role);

  return (
    with vf as (
      select v.*, f.fieldwork_at, f.readings_count, f.out_of_range, f.photos, f.flagged,
             date_trunc('week', f.fieldwork_at at time zone 'Africa/Maseru')::date as wk,
             extract(epoch from (v.synced_at - f.fieldwork_at)) / 3600.0 as lag_h
      from fs_visits v join fs_visit_flags() f on f.visit_id = v.id
    ),
    -- the first fieldwork date each farmer was ever engaged
    first_touch as (
      select farmer_id, min(fieldwork_at) as first_at
      from vf where farmer_id is not null group by farmer_id
    ),
    last_touch as (
      select farmer_id, max(fieldwork_at) as last_at
      from vf where farmer_id is not null group by farmer_id
    ),
    weeks as (
      select (v_this_week - (g * 7))::date as wk
      from generate_series(0, v_weeks - 1) g
    ),
    weekly as (
      select w.wk,
             count(vf.id) as visits,
             count(vf.id) filter (where vf.ai_administered) as ai_visits,
             count(vf.id) filter (where vf.flagged) as flagged,
             coalesce(sum(vf.readings_count) filter (where vf.farm_id is not null), 0) as readings,
             (select count(*) from first_touch ft
               where date_trunc('week', ft.first_at at time zone 'Africa/Maseru')::date = w.wk) as new_farmers,
             count(distinct vf.supervisor_id) as active_fs
      from weeks w left join vf on vf.wk = w.wk
      group by w.wk
    ),
    sup as (
      select s.id, s.name, s.username, s.active, s.assigned_site_ids,
             (select string_agg(st.sub_area, ' + ' order by st.id)
                from fs_sites st where st.id = any(s.assigned_site_ids)) as station
      from fs_supervisors s where s.role = 'supervisor'
    ),
    per_sup as (
      select s.id, s.name, s.username, s.active, s.station,
             count(vf.id) as visits,
             count(vf.id) filter (where vf.fieldwork_at > v_now - interval '7 days')  as visits_7d,
             count(vf.id) filter (where vf.fieldwork_at > v_now - interval '28 days') as visits_28d,
             count(vf.id) filter (where vf.fieldwork_at <= v_now - interval '28 days'
                                    and vf.fieldwork_at >  v_now - interval '56 days') as visits_prev_28d,
             count(distinct (vf.fieldwork_at at time zone 'Africa/Maseru')::date)
               filter (where vf.fieldwork_at > v_now - interval '28 days') as active_days_28d,
             count(vf.id) filter (where vf.ai_administered) as ai_visits,
             count(vf.id) filter (where vf.flagged) as flagged,
             count(vf.id) filter (where vf.issue is not null) as issues,
             count(vf.id) filter (where vf.photos = 0) as no_photo,
             percentile_cont(0.5) within group (order by vf.lag_h)
               filter (where vf.lag_h is not null) as median_lag_h,
             max(vf.fieldwork_at) as last_fieldwork_at,
             max(vf.synced_at)    as last_synced_at,
             -- coverage of the farmers at their own station, by anyone
             (select count(*) from fs_farmers fa
               where fa.active and fa.site_id = any(s.assigned_site_ids)) as station_farmers,
             (select count(*) from fs_farmers fa join first_touch ft on ft.farmer_id = fa.id
               where fa.active and fa.site_id = any(s.assigned_site_ids)) as station_engaged
      from sup s left join vf on vf.supervisor_id = s.id
      group by s.id, s.name, s.username, s.active, s.station, s.assigned_site_ids
    ),
    per_site as (
      select st.id as site_id, st.sub_area, st.district, st.is_validation_site,
             (select count(*) from fs_farmers fa where fa.site_id = st.id and fa.active) as farmers_total,
             (select count(*) from fs_farmers fa join first_touch ft on ft.farmer_id = fa.id
               where fa.site_id = st.id and fa.active) as farmers_engaged,
             (select count(*) from fs_farmers fa join last_touch lt on lt.farmer_id = fa.id
               where fa.site_id = st.id and fa.active
                 and lt.last_at < v_now - interval '42 days') as farmers_lapsed,
             (select count(*) from vf where vf.site_id = st.id
                and vf.fieldwork_at > v_now - interval '28 days') as visits_28d,
             (select count(*) from vf where vf.site_id = st.id and vf.issue is not null) as issues,
             (select max(vf.fieldwork_at) from vf where vf.site_id = st.id) as last_fieldwork_at
      from fs_sites st
    )
    select jsonb_build_object(
      'generated_at', v_now,
      'weeks', v_weeks,
      'weekly', (select coalesce(jsonb_agg(to_jsonb(w) order by w.wk), '[]'::jsonb) from weekly w),
      'quality', (
        select jsonb_build_object(
          'visits',        count(*),
          'flagged',       count(*) filter (where flagged),
          'gps_missing',   count(*) filter (where gps_lat is null),
          'gps_far',       count(*) filter (where distance_from_site_m > 500),
          'out_of_range',  count(*) filter (where out_of_range > 0),
          'no_photo',      count(*) filter (where photos = 0),
          'no_farmer',     count(*) filter (where farmer_id is null),
          'ai_unanswered', count(*) filter (where ai_administered is null),
          'median_lag_h',  percentile_cont(0.5) within group (order by lag_h),
          'p90_lag_h',     percentile_cont(0.9) within group (order by lag_h)
        ) from vf
      ),
      'coverage', jsonb_build_object(
        'farmers', (select count(*) from fs_farmers where active),
        'engaged', (select count(*) from fs_farmers fa join first_touch ft on ft.farmer_id = fa.id
                     where fa.active),
        'new_28d', (select count(*) from first_touch where first_at > v_now - interval '28 days'),
        'new_prev_28d', (select count(*) from first_touch
                          where first_at <= v_now - interval '28 days'
                            and first_at >  v_now - interval '56 days'),
        'lapsed', (select count(*) from fs_farmers fa join last_touch lt on lt.farmer_id = fa.id
                    where fa.active and lt.last_at < v_now - interval '42 days')
      ),
      'issues', jsonb_build_object(
        'total', (select count(*) from vf where issue is not null),
        'last_28d', (select count(*) from vf where issue is not null
                       and fieldwork_at > v_now - interval '28 days'),
        'recent', (select coalesce(jsonb_agg(x order by x->>'at' desc), '[]'::jsonb) from (
                     select jsonb_build_object('id', vf.id, 'issue', vf.issue, 'at', vf.fieldwork_at,
                                               'site', st.sub_area, 'supervisor', s.name) as x
                     from vf join fs_sites st on st.id = vf.site_id
                             join fs_supervisors s on s.id = vf.supervisor_id
                     where vf.issue is not null
                     order by vf.fieldwork_at desc limit 25) t)
      ),
      'supervisors', (select coalesce(jsonb_agg(to_jsonb(p) order by p.name), '[]'::jsonb) from per_sup p),
      'sites', (select coalesce(jsonb_agg(to_jsonb(p) order by p.site_id), '[]'::jsonb) from per_site p),
      'validation', jsonb_build_object(
        'readings_done', (select count(*) from fs_readings r join fs_visits v on v.id = r.visit_id
                           where r.value is not null and v.farm_id is not null),
        'readings_28d', (select coalesce(sum(readings_count), 0) from vf
                          where farm_id is not null and fieldwork_at > v_now - interval '28 days'),
        'readings_target', (select count(*) * 21 from fs_farms)
      )
    )
  );
end $$;

-- ---------------------------------------------------------------------------
-- Flat export of every live visit: one row per visit, readings pivoted into
-- columns, photos left out (they are evidence, viewed in-app). This is what an
-- analyst needs for the paired sensor/lab statistics and for any question the
-- dashboard does not answer.
-- ---------------------------------------------------------------------------
create or replace function fs_export_visits(p_token text)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_sup fs_supervisors;
begin
  v_sup := fs_auth(p_token);
  perform fs_guard_monitor(v_sup.role);
  return (
    select coalesce(jsonb_agg(row_to_json(t)::jsonb order by t.fieldwork_at), '[]'::jsonb) from (
      select v.id as visit_id,
             f.fieldwork_at, v.synced_at,
             s.name as supervisor, st.district, st.rc, st.sub_area as site,
             fm.label as farm, fa.name as farmer, fa.village as farmer_village,
             fa.gender as farmer_gender,
             case when v.ai_administered then 'AI'
                  when v.ai_administered = false then 'Conventional' end as advisory,
             v.issue, v.gps_lat, v.gps_lon, v.gps_accuracy_m,
             round(v.distance_from_site_m::numeric) as distance_from_site_m,
             f.flagged as quality_flag, f.out_of_range as readings_out_of_range,
             f.photos, v.sample_collected, v.sample_id, v.notes,
             (select jsonb_object_agg(r.parameter || '_' || r.replicate, r.value)
                from fs_readings r where r.visit_id = v.id and r.value is not null) as readings
      from fs_visits v
      join fs_visit_flags() f on f.visit_id = v.id
      join fs_supervisors s on s.id = v.supervisor_id
      join fs_sites st on st.id = v.site_id
      left join fs_farms fm on fm.id = v.farm_id
      left join fs_farmers fa on fa.id = v.farmer_id
    ) t
  );
end $$;

grant execute on function fs_insights(text, int)    to anon;
grant execute on function fs_export_visits(text)    to anon;

commit;
