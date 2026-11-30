-- =============================================================================
-- v13: managers maintain the farmer roll — add, remove, restore
--
-- Removal is deactivation, not deletion. fs_visits.farmer_id points at these
-- rows, so deleting one would orphan the visit history that proves the work
-- happened. fs_bootstrap already returns only active farmers, so deactivating
-- takes the farmer out of every list and picker immediately — which is what
-- "delete" means to the person using the app — while the visits keep their
-- link. It is also the same approach the August workbook update used for the
-- farmers the workbook dropped.
--
-- A farmer a manager adds joins the official roll (source='profiled'), so the
-- Field Supervisors cannot edit it, matching the v12 rule. registered_by still
-- records who added it, so office-added and workbook-loaded stay tellable
-- apart.
--
-- Applied to project AI-FS as migration fs_manager_farmer_admin.
-- =============================================================================

begin;

-- 1. a manager's new farmer joins the managed roll ----------------------------
create or replace function fs_register_farmer(p_token text, p_farmer jsonb)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_sup      fs_supervisors;
  v_id       uuid;
  v_site     int;
  v_existing fs_farmers;
  v_mgr      boolean;
begin
  v_sup := fs_auth(p_token);
  perform fs_guard_not_viewer(v_sup.role);
  v_mgr := v_sup.role = 'manager';

  v_id   := nullif(p_farmer->>'id','')::uuid;
  v_site := nullif(p_farmer->>'site_id','')::int;

  if coalesce(trim(p_farmer->>'name'),'') = '' then
    raise exception 'Farmer name is required';
  end if;

  if v_id is not null then
    select * into v_existing from fs_farmers where id = v_id;
  end if;

  if v_existing.id is not null and v_existing.source = 'profiled' and not v_mgr then
    raise exception 'Only a manager can change a pre-loaded farmer''s details. '
                    'Ask the programme manager to correct it.'
      using errcode = '28000';
  end if;

  if v_sup.role = 'supervisor'
     and coalesce(array_length(v_sup.assigned_site_ids, 1), 0) > 0 then
    if v_existing.id is null
       and not (coalesce(v_site, -1) = any(v_sup.assigned_site_ids)) then
      raise exception 'You can only register farmers at your own station (%)',
        (select string_agg(sub_area, ' + ' order by id) from fs_sites
         where id = any(v_sup.assigned_site_ids));
    end if;
    if v_existing.id is not null
       and not (v_existing.site_id = any(v_sup.assigned_site_ids)) then
      raise exception 'That farmer belongs to another station';
    end if;
  end if;

  if v_existing.id is not null then
    update fs_farmers set
      name    = trim(p_farmer->>'name'),
      village = nullif(trim(coalesce(p_farmer->>'village','')),''),
      gender  = nullif(p_farmer->>'gender',''),
      age     = nullif(p_farmer->>'age','')::int,
      phone   = nullif(trim(coalesce(p_farmer->>'phone','')),''),
      production = case when v_mgr and p_farmer ? 'production'
                        then nullif(trim(coalesce(p_farmer->>'production','')),'')
                        else production end,
      field_size = case when v_mgr and p_farmer ? 'field_size'
                        then nullif(trim(coalesce(p_farmer->>'field_size','')),'')
                        else field_size end,
      crops      = case when v_mgr and p_farmer ? 'crops'
                        then nullif(trim(coalesce(p_farmer->>'crops','')),'')
                        else crops end,
      system     = case when v_mgr and p_farmer ? 'system'
                        then nullif(trim(coalesce(p_farmer->>'system','')),'')
                        else system end
    where id = v_id;
    return jsonb_build_object('ok', true, 'id', v_id, 'created', false);
  end if;

  if v_site is null then
    raise exception 'Choose a site for this farmer';
  end if;

  insert into fs_farmers (id, site_id, name, village, gender, age, phone,
                          production, field_size, crops, system,
                          source, registered_by)
  values (coalesce(v_id, gen_random_uuid()), v_site, trim(p_farmer->>'name'),
          nullif(trim(coalesce(p_farmer->>'village','')),''),
          nullif(p_farmer->>'gender',''),
          nullif(p_farmer->>'age','')::int,
          nullif(trim(coalesce(p_farmer->>'phone','')),''),
          case when v_mgr then nullif(trim(coalesce(p_farmer->>'production','')),'') end,
          case when v_mgr then nullif(trim(coalesce(p_farmer->>'field_size','')),'') end,
          case when v_mgr then nullif(trim(coalesce(p_farmer->>'crops','')),'') end,
          case when v_mgr then nullif(trim(coalesce(p_farmer->>'system','')),'') end,
          case when v_mgr then 'profiled' else 'fs_registered' end,
          v_sup.id)
  on conflict (id) do nothing
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', coalesce(v_id, (p_farmer->>'id')::uuid),
                            'created', v_id is not null);
end $$;

-- 2. remove / restore ---------------------------------------------------------
create or replace function fs_set_farmer_active(p_token text, p_farmer_id uuid,
                                                p_active boolean)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_sup fs_supervisors;
  v_far fs_farmers;
  v_visits int;
begin
  v_sup := fs_auth(p_token);
  if v_sup.role <> 'manager' then
    raise exception 'Managers only' using errcode = '28000';
  end if;
  if p_active is null then
    raise exception 'Say whether the farmer should be active';
  end if;

  select * into v_far from fs_farmers where id = p_farmer_id;
  if not found then
    raise exception 'Unknown farmer';
  end if;

  select count(*) into v_visits from fs_visits where farmer_id = p_farmer_id;

  update fs_farmers set active = p_active where id = p_farmer_id;

  return jsonb_build_object('ok', true, 'id', p_farmer_id, 'active', p_active,
                            'name', v_far.name, 'visits_kept', v_visits);
end $$;

-- 3. what has been removed, so it can be put back -----------------------------
create or replace function fs_inactive_farmers(p_token text)
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_sup fs_supervisors;
begin
  v_sup := fs_auth(p_token);
  perform fs_guard_monitor(v_sup.role);
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', f.id, 'name', f.name, 'village', f.village, 'phone', f.phone,
      'site_id', f.site_id, 'site', st.sub_area, 'source', f.source,
      'visits', (select count(*) from fs_visits v where v.farmer_id = f.id)
    ) order by st.sub_area, f.name), '[]'::jsonb)
    from fs_farmers f
    join fs_sites st on st.id = f.site_id
    where not f.active
  );
end $$;

grant execute on function fs_register_farmer(text, jsonb)             to anon;
grant execute on function fs_set_farmer_active(text, uuid, boolean)   to anon;
grant execute on function fs_inactive_farmers(text)                   to anon;

commit;
