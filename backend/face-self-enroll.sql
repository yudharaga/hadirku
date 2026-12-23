-- ============================================================================
-- HadirKu HADIRKU-FACE-v1 — OPSIONAL: karyawan daftar wajah sendiri ke server
-- Jalankan SEKALI di Supabase Dashboard > SQL Editor bila ingin template wajah
-- hasil pendaftaran sendiri oleh karyawan tersimpan di server (lintas perangkat).
--
-- Tanpa SQL ini pun fitur wajah sudah jalan:
--   * Admin mendaftarkan wajah pekerja dari menu Pekerja -> tersimpan di server
--     (kolom data jsonb tabel employees, RLS admin semua / karyawan hanya dirinya).
--   * Karyawan mendaftarkan wajah sendiri dari HP-nya -> template tersimpan di
--     perangkat itu saja sampai admin mendaftarkan ulang dari dashboard.
--
-- SQL ini membuka policy update baris employees milik sendiri untuk karyawan,
-- DENGAN trigger penjaga: non-admin hanya boleh mengubah field wajah
-- (faceTemplate, faceEnrolledAt, faceLocalOnly) — upah/nama/project tetap
-- tidak bisa diubah karyawan lewat API langsung.
-- Aman dijalankan ulang.
-- ============================================================================

create or replace function public.guard_employee_self_update()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  old_clean jsonb;
  new_clean jsonb;
begin
  if public.is_admin() then
    return new;
  end if;
  if new.company_id <> old.company_id or new.id <> old.id
     or new.employee_id is distinct from old.employee_id then
    raise exception 'Karyawan hanya boleh memperbarui template wajahnya sendiri';
  end if;
  old_clean := old.data - 'faceTemplate' - 'faceEnrolledAt' - 'faceLocalOnly';
  new_clean := new.data - 'faceTemplate' - 'faceEnrolledAt' - 'faceLocalOnly';
  if old_clean <> new_clean then
    raise exception 'Karyawan hanya boleh memperbarui template wajahnya sendiri';
  end if;
  return new;
end $$;

drop trigger if exists employees_guard_self_update on public.employees;
create trigger employees_guard_self_update
  before update on public.employees
  for each row execute function public.guard_employee_self_update();

drop policy if exists employees_face_self_update on public.employees;
create policy employees_face_self_update on public.employees for update to authenticated
  using (company_id = public.my_company() and employee_id = public.my_employee())
  with check (company_id = public.my_company() and employee_id = public.my_employee());
