# Backend HadirKu (Supabase) — Panduan Pasang

Status: **MVP siap pasang, belum live.** Folder kerja `hadirku-backend/` adalah
salinan aplikasi; versi live di GitHub Pages belum diubah. Selama
`SUPABASE_URL`/`SUPABASE_ANON_KEY` di `index.html` masih kosong, aplikasi jalan
persis seperti sekarang (mode lokal demo, login admin/admin123 & putu/putu123).

## Cara kerja singkat

- Login memakai **Supabase Auth**. Username aplikasi dipetakan menjadi email
  turunan `username@hadirku.local` — email ini tidak pernah dikirimi surat,
  jadi reset password lewat email tidak tersedia (admin reset dari dashboard
  Supabase bila perlu).
- Data koleksi (project, pekerja, absensi, kasbon, lembur, pembayaran,
  pengajuan) disimpan per baris di tabel masing-masing: `id` aplikasi +
  `company_id` + `employee_id` pemilik + isi objek sebagai `data` JSON.
  Pengaturan gaji di `company_settings`, akun di `profiles`.
- **RLS aktif di semua tabel, tidak ada akses anon.** Admin mengakses semua
  data perusahaannya. Karyawan hanya baris miliknya sendiri; project &
  pengaturan boleh dibaca; karyawan hanya boleh menulis absensi dan
  pengajuannya sendiri (kasbon/lembur/gaji hanya baca).
- Anti dobel di database: satu absen *masuk* diterima/terlambat per karyawan
  per hari, dan satu pembayaran gaji per karyawan per periode.
- Password tidak pernah dikirim/disimpan aplikasi — hanya di Supabase Auth
  (ter-hash). **Service-role key tidak boleh ditaruh di client**; yang dipakai
  hanya anon key (aman karena dijaga RLS).
- Setiap `save()` di aplikasi menyinkronkan perubahan per koleksi (debounce
  ±0,7 detik), ada indikator ☁ di topbar, dan perubahan saat offline masuk
  antrean persisten di perangkat yang dikirim ulang saat online/login lagi.

## Langkah pasang

1. **Buat project Supabase baru** khusus HadirKu (jangan campur project
   laporan Ocean Jaya). Catat **Project URL** dan **anon public key** dari
   Settings → API.
2. **Matikan konfirmasi email:** Authentication → Providers → Email →
   nonaktifkan *Confirm email*. Wajib, karena email turunan
   `@hadirku.local` tidak bisa menerima surat konfirmasi.
3. **Jalankan SQL:** buka SQL Editor, tempel seluruh isi
   `backend/supabase-schema.sql`, Run. Hasil query terakhir menampilkan
   `bootstrap_code` — **catat kode itu**, itu kunci membuat admin pertama
   (sekali pakai, jangan dibagikan). SQL aman dijalankan ulang.
4. **Isi config client:** di `index.html` baris ±158, isi
   `SUPABASE_URL` dan `SUPABASE_ANON_KEY` dari langkah 1.
5. **Buat admin pertama (instalasi baru saja):** jalur bootstrap lama —
   bila UI login sederhana sudah terpasang dan belum ada admin sama sekali,
   buat user Auth `admin@hadirku.local` + profil admin dari dashboard/SQL.
   Instalasi yang sudah punya admin tidak perlu langkah ini.
   Login pertama admin otomatis mengunggah master data awal (3 project +
   6 pekerja contoh + pengaturan gaji) **tanpa** riwayat absensi/kasbon
   contoh — sesuaikan/hapus data contoh itu dari menu Project & Pekerja
   sebelum dipakai beneran.
6. **Buat akun karyawan (login sederhana, tanpa kode):** admin masuk menu
   *User & Role* → tambah user, isi username + **password awal** (kosongkan
   bila ingin dibuatkan otomatis; ditampilkan sekali sesudah akun jadi).
   Berikan username + password awal itu ke karyawannya — dia tinggal login,
   lalu bisa mengganti password sendiri lewat tombol *Ganti Password* di
   sidebar. Di belakang layar aplikasi memakai client Supabase kedua untuk
   mendaftarkan akun itu (sesi admin tidak terganggu); mekanisme undangan
   lama hanya internal/kompatibilitas akun lama dan tidak tampil di UI.
   - Ubah role/status/nama user tetap dari menu User & Role.
   - Hapus user menghapus profilnya (akses langsung mati); akun Auth-nya
     masih ada di dashboard Supabase dan bisa dihapus manual di sana.
   - Username tidak bisa diganti; password user lain tidak bisa diganti dari
     aplikasi (orangnya mengganti sendiri; reset lewat Authentication →
     Users di dashboard bila darurat).
7. **Deploy GitHub Pages:** salin `index.html` (+ `sw.js`, manifest, ikon bila
   berubah) ke repo `yudharaga/hadirku`, commit, push, lalu verifikasi URL
   live dan login admin+karyawan dari dua perangkat berbeda.
8. **Rebuild APK:** salin `index.html` baru ke `hadirku-apk/www/` (sesuai
   struktur wrapper yang ada), jalankan `hadirku-apk/build.sh`, kirim link
   download APK baru ke Yudha. APK lama tetap mode lokal sampai diganti.

## Batasan jujur MVP ini

- **Belum teruji live** terhadap project Supabase sungguhan (SQL belum
  dieksekusi, login/RLS/sinkronisasi antar perangkat belum dibuktikan).
  Uji pertama wajib: daftar admin via bootstrap, buat undangan karyawan,
  login karyawan di HP lain, absen, lalu cek dashboard admin berubah dan
  karyawan tidak bisa melihat data karyawan lain.
- Konflik dua perangkat mengubah data yang sama: yang terakhir tersinkron
  menang (last-write-wins), belum ada penggabungan per field.
- ID data baru berbasis epoch detik agar jarang bentrok antar perangkat;
  bila bentrok, server menolak dan aplikasi memuat ulang data dari server.
- Antrean offline tersimpan per perangkat dan hanya dikirim saat akun yang
  sama login lagi di perangkat itu.
- Scan wajah & GPS masih saklar tes seperti sekarang; verifikasi wajah asli,
  anti fake-GPS native, foto absen ke storage, dan jam server adalah tahap 2.
- Reset password mandiri belum ada (email turunan tidak menerima surat).
- Satu perusahaan per deployment (skema sudah punya `company_id`, tetapi
  undangan/bootstrap diarahkan ke satu perusahaan seed).
- Paket gratis Supabase bisa pause bila lama tidak aktif — pantau sebelum
  dipakai klien beneran.

## Tes yang sudah jalan

- `node test/sync-core.test.js` — mapping state↔baris, round-trip, diff
  insert/update/delete, password tidak ikut payload, profil→user. Lulus.
- `node --check` untuk kedua blok JS di `index.html`. Lulus.
- Server lokal + curl: halaman terlayani 200. (Render visual & login live
  belum diuji — butuh project Supabase + SQL jalan dulu.)
