-- ============================================================================
-- HadirKu — skema backend MVP (Supabase / PostgreSQL)
-- Jalankan SEKALI di Supabase Dashboard > SQL Editor (project HadirKu baru).
-- Aman dijalankan ulang (idempotent-ish): tabel/policy dibuat bila belum ada.
--
-- Desain ringkas:
--   * Login pakai Supabase Auth. Username aplikasi dipetakan client menjadi
--     email turunan  username@hadirku.local  (tidak pernah dikirim email;
--     WAJIB matikan "Confirm email" di Authentication > Providers > Email).
--   * profiles  = akun aplikasi (role admin/karyawan, terhubung ke employee).
--   * Koleksi aplikasi (projects, employees, attendance, cash, overtime,
--     payments, requests) disimpan pola: id bigint (id lokal aplikasi),
--     company_id, employee_id (pemilik baris, untuk RLS karyawan), data jsonb
--     (isi objek aplikasi apa adanya, TANPA password).
--   * RLS: tidak ada akses anon. Admin = semua data perusahaannya.
--     Karyawan = hanya baris employee_id miliknya; projects & settings
--     boleh dibaca semua user perusahaan; karyawan hanya boleh menulis
--     attendance + requests miliknya sendiri.
--   * Akun baru TIDAK dibuat admin langsung (itu butuh service-role key yang
--     tidak boleh ada di client). Admin membuat "kode undangan" dari menu
--     User & Role, lalu orangnya daftar sendiri + klaim kode (RPC claim_invite).
--   * Admin pertama: SQL ini membuat satu kode undangan bootstrap acak dan
--     menampilkannya di hasil query terakhir (kolom bootstrap_code).
--     Kode itu sekali pakai. Simpan baik-baik, jangan dibagikan.
-- ============================================================================

create extension if not exists pgcrypto;

-- ---------- Perusahaan ----------
create table if not exists public.companies (
  id         uuid primary key,
  name       text not null,
  created_at timestamptz not null default now()
);
-- Satu perusahaan untuk MVP. UUID tetap agar seed idempotent (bukan rahasia).
insert into public.companies (id, name)
values ('11111111-1111-4111-8111-111111111111', 'Perusahaan HadirKu')
on conflict (id) do nothing;

-- ---------- Profil akun ----------
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  company_id  uuid not null references public.companies(id),
  local_id    bigint not null,               -- id user di aplikasi (S.users[].id)
  username    text not null,
  name        text not null,
  role        text not null check (role in ('admin','karyawan')),
  employee_id bigint,                        -- null untuk admin murni
  active      boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (company_id, local_id),
  unique (company_id, username)
);
create unique index if not exists profiles_one_employee_idx
  on public.profiles (company_id, employee_id) where employee_id is not null;

-- ---------- Kode undangan ----------
create table if not exists public.invites (
  id          uuid primary key default gen_random_uuid(),
  company_id  uuid not null references public.companies(id),
  code        text not null unique,
  username    text not null,
  name        text not null,
  role        text not null check (role in ('admin','karyawan')),
  employee_id bigint,
  is_bootstrap boolean not null default false,
  used_by     uuid references auth.users(id),
  used_at     timestamptz,
  created_at  timestamptz not null default now()
);

-- ---------- Tabel koleksi aplikasi ----------
-- attendance punya kolom tambahan date_key/type/status untuk constraint
-- anti absen-masuk dobel; kolom itu diisi client dari data yang sama.
create table if not exists public.projects (
  id bigint not null, company_id uuid not null references public.companies(id),
  employee_id bigint, data jsonb not null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (company_id, id)
);
create table if not exists public.employees (
  id bigint not null, company_id uuid not null references public.companies(id),
  employee_id bigint, data jsonb not null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (company_id, id)
);
create table if not exists public.attendance (
  id bigint not null, company_id uuid not null references public.companies(id),
  employee_id bigint, data jsonb not null,
  date_key text, type text, status text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (company_id, id)
);
create table if not exists public.cash (
  id bigint not null, company_id uuid not null references public.companies(id),
  employee_id bigint, data jsonb not null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (company_id, id)
);
create table if not exists public.overtime (
  id bigint not null, company_id uuid not null references public.companies(id),
  employee_id bigint, data jsonb not null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (company_id, id)
);
create table if not exists public.payments (
  id bigint not null, company_id uuid not null references public.companies(id),
  employee_id bigint, data jsonb not null,
  period text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (company_id, id)
);
create table if not exists public.requests (
  id bigint not null, company_id uuid not null references public.companies(id),
  employee_id bigint, data jsonb not null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (company_id, id)
);
create table if not exists public.company_settings (
  company_id uuid primary key references public.companies(id),
  data jsonb not null,
  updated_at timestamptz not null default now()
);
insert into public.company_settings (company_id, data)
values ('11111111-1111-4111-8111-111111111111',
        '{"monthWorkdays":25,"overtimeMultiplier":1.5,"halfDayNetMin":240,"breakMin":60}'::jsonb)
on conflict (company_id) do nothing;

-- Anti dobel: satu absen MASUK diterima/terlambat per karyawan per hari.
-- (Percobaan ditolak fake GPS / luar radius boleh tercatat berkali-kali.)
create unique index if not exists attendance_one_masuk_per_day_idx
  on public.attendance (company_id, employee_id, date_key)
  where type = 'masuk' and status in ('diterima','terlambat');
-- Anti bayar dobel: satu pembayaran per karyawan per periode.
create unique index if not exists payments_one_per_period_idx
  on public.payments (company_id, employee_id, period) where period is not null;

-- ---------- Helper RLS (security definer agar tidak rekursi) ----------
create or replace function public.my_profile()
returns public.profiles language sql stable security definer set search_path = public as $$
  select * from public.profiles where id = auth.uid() and active limit 1
$$;
create or replace function public.my_company()
returns uuid language sql stable security definer set search_path = public as $$
  select company_id from public.my_profile()
$$;
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select role = 'admin' from public.my_profile()), false)
$$;
create or replace function public.my_employee()
returns bigint language sql stable security definer set search_path = public as $$
  select employee_id from public.my_profile()
$$;

-- ---------- Trigger updated_at ----------
create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$
begin new.updated_at = now(); return new; end $$;
do $$
declare t text;
begin
  foreach t in array array['profiles','projects','employees','attendance','cash',
                           'overtime','payments','requests','company_settings']
  loop
    execute format('drop trigger if exists %I_touch on public.%I', t, t);
    execute format('create trigger %I_touch before update on public.%I
                    for each row execute function public.touch_updated_at()', t, t);
  end loop;
end $$;

-- Jaga-jaga: admin aktif terakhir tidak boleh diturunkan/dinonaktifkan/dihapus,
-- dan company_id profil tidak boleh diganti dari client.
create or replace function public.guard_profile()
returns trigger language plpgsql security definer set search_path = public as $$
declare admins int;
begin
  if tg_op = 'UPDATE' and new.company_id <> old.company_id then
    raise exception 'company_id tidak boleh diubah';
  end if;
  if old.role = 'admin' and old.active
     and (tg_op = 'DELETE' or new.role <> 'admin' or not new.active) then
    select count(*) into admins from public.profiles
     where company_id = old.company_id and role = 'admin' and active and id <> old.id;
    if admins = 0 then raise exception 'Admin aktif terakhir tidak boleh dihapus/dinonaktifkan/diturunkan'; end if;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end $$;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before update or delete on public.profiles
  for each row execute function public.guard_profile();

-- ---------- Klaim undangan -> buat profil ----------
-- Dipanggil client setelah signUp. Kode sekali pakai dan username undangan
-- harus sama dengan username akun yang mendaftar.
create or replace function public.claim_invite(p_code text)
returns public.profiles language plpgsql security definer set search_path = public as $$
declare
  inv public.invites; prof public.profiles; my_email text; next_local bigint;
begin
  if auth.uid() is null then raise exception 'Harus login dulu'; end if;
  if exists (select 1 from public.profiles where id = auth.uid()) then
    raise exception 'Akun ini sudah punya profil';
  end if;
  select email into my_email from auth.users where id = auth.uid();
  select * into inv from public.invites
   where code = p_code and used_by is null for update;
  if not found then raise exception 'Kode undangan tidak valid atau sudah dipakai'; end if;
  if split_part(my_email, '@', 1) <> inv.username then
    raise exception 'Kode undangan ini untuk username lain';
  end if;
  select coalesce(max(local_id), 0) + 1 into next_local
    from public.profiles where company_id = inv.company_id;
  insert into public.profiles (id, company_id, local_id, username, name, role, employee_id)
  values (auth.uid(), inv.company_id, next_local, inv.username, inv.name, inv.role, inv.employee_id)
  returning * into prof;
  update public.invites set used_by = auth.uid(), used_at = now() where id = inv.id;
  return prof;
end $$;
revoke all on function public.claim_invite(text) from public, anon;
grant execute on function public.claim_invite(text) to authenticated;

-- ---------- RLS ----------
alter table public.companies        enable row level security;
alter table public.profiles         enable row level security;
alter table public.invites          enable row level security;
alter table public.projects         enable row level security;
alter table public.employees        enable row level security;
alter table public.attendance       enable row level security;
alter table public.cash             enable row level security;
alter table public.overtime         enable row level security;
alter table public.payments         enable row level security;
alter table public.requests         enable row level security;
alter table public.company_settings enable row level security;

-- companies: user perusahaan boleh baca baris perusahaannya.
drop policy if exists companies_select on public.companies;
create policy companies_select on public.companies for select to authenticated
  using (id = public.my_company());

-- profiles: admin lihat/ubah/hapus semua profil perusahaannya; karyawan
-- hanya lihat profil sendiri. Insert TIDAK ada policy-nya: profil hanya
-- lahir lewat RPC claim_invite (security definer).
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or (public.is_admin() and company_id = public.my_company()));
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated
  using (public.is_admin() and company_id = public.my_company())
  with check (public.is_admin() and company_id = public.my_company());
drop policy if exists profiles_delete on public.profiles;
create policy profiles_delete on public.profiles for delete to authenticated
  using (public.is_admin() and company_id = public.my_company() and id <> auth.uid());

-- invites: hanya admin perusahaan yang boleh buat/lihat/hapus undangan.
drop policy if exists invites_admin_all on public.invites;
create policy invites_admin_all on public.invites for all to authenticated
  using (public.is_admin() and company_id = public.my_company())
  with check (public.is_admin() and company_id = public.my_company());

-- projects & settings: semua user perusahaan boleh baca, admin yang menulis.
drop policy if exists projects_select on public.projects;
create policy projects_select on public.projects for select to authenticated
  using (company_id = public.my_company());
drop policy if exists projects_write on public.projects;
create policy projects_write on public.projects for all to authenticated
  using (public.is_admin() and company_id = public.my_company())
  with check (public.is_admin() and company_id = public.my_company());
drop policy if exists settings_select on public.company_settings;
create policy settings_select on public.company_settings for select to authenticated
  using (company_id = public.my_company());
drop policy if exists settings_write on public.company_settings;
create policy settings_write on public.company_settings for all to authenticated
  using (public.is_admin() and company_id = public.my_company())
  with check (public.is_admin() and company_id = public.my_company());

-- employees: admin semua; karyawan hanya baris dirinya (employee_id = id-nya).
drop policy if exists employees_select on public.employees;
create policy employees_select on public.employees for select to authenticated
  using (company_id = public.my_company()
         and (public.is_admin() or employee_id = public.my_employee()));
drop policy if exists employees_write on public.employees;
create policy employees_write on public.employees for all to authenticated
  using (public.is_admin() and company_id = public.my_company())
  with check (public.is_admin() and company_id = public.my_company());

-- attendance & requests: admin semua; karyawan baca+tulis hanya miliknya.
-- Karyawan tidak boleh menghapus/mengubah absensi (anti manipulasi riwayat);
-- pengajuan sendiri boleh diubah/dihapus selama masih miliknya.
drop policy if exists attendance_select on public.attendance;
create policy attendance_select on public.attendance for select to authenticated
  using (company_id = public.my_company()
         and (public.is_admin() or employee_id = public.my_employee()));
drop policy if exists attendance_insert on public.attendance;
create policy attendance_insert on public.attendance for insert to authenticated
  with check (company_id = public.my_company()
              and (public.is_admin() or employee_id = public.my_employee()));
drop policy if exists attendance_update on public.attendance;
create policy attendance_update on public.attendance for update to authenticated
  using (public.is_admin() and company_id = public.my_company())
  with check (public.is_admin() and company_id = public.my_company());
drop policy if exists attendance_delete on public.attendance;
create policy attendance_delete on public.attendance for delete to authenticated
  using (public.is_admin() and company_id = public.my_company());

drop policy if exists requests_select on public.requests;
create policy requests_select on public.requests for select to authenticated
  using (company_id = public.my_company()
         and (public.is_admin() or employee_id = public.my_employee()));
drop policy if exists requests_insert on public.requests;
create policy requests_insert on public.requests for insert to authenticated
  with check (company_id = public.my_company()
              and (public.is_admin()
                   or (employee_id = public.my_employee() and data->>'status' = 'menunggu')));
-- Update pengajuan: admin bebas (setujui/tolak). Karyawan hanya boleh mengubah
-- pengajuan sendiri yang masih "menunggu" dan hasilnya harus tetap "menunggu"
-- (tidak bisa menyetujui pengajuannya sendiri lewat API langsung).
drop policy if exists requests_update on public.requests;
create policy requests_update on public.requests for update to authenticated
  using (company_id = public.my_company()
         and (public.is_admin()
              or (employee_id = public.my_employee() and data->>'status' = 'menunggu')))
  with check (company_id = public.my_company()
              and (public.is_admin()
                   or (employee_id = public.my_employee() and data->>'status' = 'menunggu')));
drop policy if exists requests_delete on public.requests;
create policy requests_delete on public.requests for delete to authenticated
  using (company_id = public.my_company()
         and (public.is_admin() or employee_id = public.my_employee()));

-- cash, overtime, payments: karyawan hanya BACA miliknya; tulis hanya admin.
do $$
declare t text;
begin
  foreach t in array array['cash','overtime','payments']
  loop
    execute format('drop policy if exists %I_select on public.%I', t, t);
    execute format('create policy %I_select on public.%I for select to authenticated
      using (company_id = public.my_company()
             and (public.is_admin() or employee_id = public.my_employee()))', t, t);
    execute format('drop policy if exists %I_write on public.%I', t, t);
    execute format('create policy %I_write on public.%I for all to authenticated
      using (public.is_admin() and company_id = public.my_company())
      with check (public.is_admin() and company_id = public.my_company())', t, t);
  end loop;
end $$;

-- ---------- Undangan bootstrap admin pertama ----------
-- Hanya dibuat bila belum ada profil sama sekali dan belum ada bootstrap
-- yang belum terpakai. Kode acak; hasil query di bawah menampilkannya.
insert into public.invites (company_id, code, username, name, role, employee_id, is_bootstrap)
select '11111111-1111-4111-8111-111111111111',
       'HADIRKU-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10)),
       'admin', 'Admin HadirKu', 'admin', null, true
where not exists (select 1 from public.profiles)
  and not exists (select 1 from public.invites where is_bootstrap and used_by is null);

-- CATAT kode ini (sekali pakai, untuk daftar admin pertama username "admin"):
select code as bootstrap_code, username as bootstrap_username
from public.invites where is_bootstrap and used_by is null;

-- ---------- Cascade hapus pekerja (HADIRKU-CASCADE-DELETE-v1) ----------
-- Hapus baris employees = hapus semua log terkait pekerja itu di server:
-- absensi, pengajuan, kasbon, lembur, pembayaran, undangan, dan profil
-- karyawan terhubung. Profil admin terhubung hanya dilepas tautannya.
-- Client HadirKu juga melakukan cascade yang sama lewat API admin, jadi
-- trigger ini pengaman tambahan di sisi server (aman bila keduanya jalan).
-- Jalankan ulang file ini di SQL Editor untuk mengaktifkannya di server lama.
create or replace function public.cascade_delete_employee()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.attendance where company_id = old.company_id and employee_id = old.id;
  delete from public.requests   where company_id = old.company_id and employee_id = old.id;
  delete from public.cash       where company_id = old.company_id and employee_id = old.id;
  delete from public.overtime   where company_id = old.company_id and employee_id = old.id;
  delete from public.payments   where company_id = old.company_id and employee_id = old.id;
  delete from public.invites    where company_id = old.company_id and employee_id = old.id;
  delete from public.profiles   where company_id = old.company_id and employee_id = old.id and role <> 'admin';
  update public.profiles set employee_id = null
   where company_id = old.company_id and employee_id = old.id and role = 'admin';
  return old;
end $$;
drop trigger if exists employees_cascade_delete on public.employees;
create trigger employees_cascade_delete before delete on public.employees
  for each row execute function public.cascade_delete_employee();
