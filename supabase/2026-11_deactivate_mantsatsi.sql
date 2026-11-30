-- Mantsatsi has left 4D Climate Solutions (Nov 2026): deactivate her account.
-- fs_login refuses inactive accounts and fs_auth ignores their sessions, so
-- this cuts both new sign-ins and her existing 60-day token immediately.
-- Deleting her sessions is belt-and-braces on top of the fs_auth check.
--
-- Run AFTER schema_v11_departure_alerts.sql so any sign-in attempt she makes
-- is logged in fs_login_alerts and emailed to info@4dcs.co.za.
-- Safe to run more than once. Her account rows and all her audited visit
-- corrections are kept — deactivation, not deletion.

update fs_supervisors set active = false where username = 'mantsatsi';

delete from fs_sessions
 where supervisor_id = (select id from fs_supervisors where username = 'mantsatsi');
