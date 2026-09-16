-- =============================================================================
-- v12: the 344 pre-loaded farmers are a manager's to change, not a Field
-- Supervisor's
--
-- Those records are the survey baseline from the AI Farm Data workbook. Until
-- now any FS could edit one at their own station, which meant 17 people could
-- quietly rewrite the reference dataset. From here:
--
--   * source='profiled'      -> managers only
--   * source='fs_registered' -> the FS who works that station may still fix
--                               their own entries (station lock unchanged)
--
-- Managers additionally gain the four profile fields that nobody could edit
-- before — production, field size, crops and system — so a wrong crop in the
-- workbook can finally be corrected in the app instead of by hand in SQL.
-- These are only read from the payload when a manager sends them, and only
-- when the key is actually present, so no edit can blank a field it did not
-- mean to touch.
--
-- Applied to project AI-FS as migration fs_profiled_farmers_manager_only.
-- =============================================================================

begin;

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

  -- the baseline roll is the manager's to correct ----------------------------
  if v_existing.id is not null and v_existing.source = 'profiled' and not v_mgr then
    raise exception 'Only a manager can change a pre-loaded farmer''s details. '
                    'Ask the programme manager to correct it.'
      using errcode = '28000';
  end if;

  -- station lock, for supervisors only ---------------------------------------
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
    -- an edit: site_id, source and registered_by never change
    update fs_farmers set
      name    = trim(p_farmer->>'name'),
      village = nullif(trim(coalesce(p_farmer->>'village','')),''),
      gender  = nullif(p_farmer->>'gender',''),
      age     = nullif(p_farmer->>'age','')::int,
      phone   = nullif(trim(coalesce(p_farmer->>'phone','')),''),
      -- survey fields: managers only, and only what they actually sent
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
                          source, registered_by)
  values (coalesce(v_id, gen_random_uuid()), v_site, trim(p_farmer->>'name'),
          nullif(trim(coalesce(p_farmer->>'village','')),''),
          nullif(p_farmer->>'gender',''),
          nullif(p_farmer->>'age','')::int,
          nullif(trim(coalesce(p_farmer->>'phone','')),''),
          'fs_registered', v_sup.id)
  on conflict (id) do nothing
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', coalesce(v_id, (p_farmer->>'id')::uuid),
                            'created', v_id is not null);
end $$;

grant execute on function fs_register_farmer(text, jsonb) to anon;

commit;
