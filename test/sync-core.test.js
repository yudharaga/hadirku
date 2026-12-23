// Uji logika murni mapping state <-> baris Supabase + diff sinkronisasi.
// Jalankan: node test/sync-core.test.js   (dari folder hadirku-backend)
const fs = require("fs"), path = require("path"), assert = require("assert");
const html = fs.readFileSync(path.join(__dirname, "..", "index.html"), "utf8");
const core = html.match(/\/\* SYNC-CORE-START[\s\S]*?\/\* SYNC-CORE-END \*\//)[0];
const vm = require("vm");
const { SYNC_COLLECTIONS, stateToRows, rowsToCollections, diffRows, profileToUser } =
  vm.runInNewContext(core + ";({SYNC_COLLECTIONS,stateToRows,rowsToCollections,diffRows,profileToUser})");

const COMPANY = "11111111-1111-4111-8111-111111111111";
const S = {
  projects: [{ id: 1, name: "Kantor", lat: -8.67, lng: 115.2, radiusM: 200, budgetIdr: 15000000 }],
  employees: [{ id: 4, name: "Putu", position: "Helper", wageType: "harian", wageIdr: 130000, projectId: 1, shiftStart: "09:00", shiftEnd: "18:00" }],
  attendance: [{ id: 10, employeeId: 4, type: "masuk", status: "diterima", dateKey: "2026-12-22", time: "08:55", projectId: 1, distanceM: 40, face: 96.8 }],
  cash: [{ id: 3, employeeId: 4, kind: "kasbon", amountIdr: 150000, note: "transport", dateKey: "2026-12-20" }],
  overtime: [{ id: 2, employeeId: 4, minutes: 120, dateKey: "2026-12-21", note: "lembur", requestId: 7 }],
  payments: [{ employeeId: 4, period: "2026-12", label: "22 Des" }],
  requests: [{ id: 7, employeeId: 4, type: "lembur", minutes: 120, dateKey: "2026-12-21", note: "", status: "disetujui" }],
  users: [{ id: 2, name: "Putu", username: "putu", password: "RAHASIA", role: "karyawan", employeeId: 4, active: true }],
};

// 1. Mapping baris: employee_id untuk RLS, kolom anti-dobel attendance, id sintetis payments
const rows = stateToRows(S, COMPANY);
assert.strictEqual(rows.projects[0].employee_id, null);
assert.strictEqual(rows.employees[0].employee_id, 4, "baris employee milik dirinya sendiri");
assert.strictEqual(rows.attendance[0].employee_id, 4);
assert.strictEqual(rows.attendance[0].date_key, "2026-12-22");
assert.strictEqual(rows.attendance[0].type, "masuk");
assert.strictEqual(rows.attendance[0].status, "diterima");
assert.strictEqual(rows.payments[0].id, 4 * 1000000 + 202612);
assert.strictEqual(rows.payments[0].period, "2026-12");
assert.ok(!("id" in rows.payments[0].data), "payments di aplikasi tidak punya id");

// 2. Password tidak pernah ikut ke baris mana pun
assert.ok(!JSON.stringify(rows).includes("RAHASIA"), "password bocor ke payload server");

// 3. Round-trip baris -> koleksi sama dengan state awal (tanpa users)
const back = rowsToCollections(rows);
for (const c of SYNC_COLLECTIONS) assert.strictEqual(JSON.stringify(back[c]), JSON.stringify(S[c]), "round-trip " + c);

// 4. Diff: tambah = insert, ubah = update, hapus = delete, sama = kosong
const S2 = JSON.parse(JSON.stringify(S));
S2.cash.push({ id: 4, employeeId: 4, kind: "potongan", amountIdr: 50000, note: "", dateKey: "2026-12-22" });
S2.attendance[0].status = "terlambat";
S2.requests = [];
const rows2 = stateToRows(S2, COMPANY);
assert.strictEqual(JSON.stringify(diffRows(rows.cash, rows2.cash).inserts.map(r => r.id)), JSON.stringify([4]));
assert.strictEqual(JSON.stringify(diffRows(rows.attendance, rows2.attendance).updates.map(r => r.id)), JSON.stringify([10]));
assert.strictEqual(JSON.stringify(diffRows(rows.requests, rows2.requests).deletes), JSON.stringify([7]));
const none = diffRows(rows.projects, rows2.projects);
assert.strictEqual(JSON.stringify([none.inserts.length, none.updates.length, none.deletes.length]), JSON.stringify([0, 0, 0]));

// 5. Profil server -> user aplikasi (tanpa password)
const u = profileToUser({ id: "uuid-1", local_id: 5, name: "Sari", username: "sari", role: "admin", employee_id: null, active: true });
assert.strictEqual(JSON.stringify(u), JSON.stringify({ id: 5, name: "Sari", username: "sari", role: "admin", employeeId: null, active: true, profileId: "uuid-1" }));

console.log("SEMUA TES LULUS (mapping, anti-bocor password, round-trip, diff, profil)");

// 6. Cascade hapus pekerja + prune log yatim (HADIRKU-CASCADE-DELETE-v1)
const core2 = vm.runInNewContext(core + ";({cascadeDeleteEmployee,pruneOrphanLogs})");
const S3 = JSON.parse(JSON.stringify(S));
S3.employees.push({ id: 5, name: "Budi", position: "Mandor", wageType: "harian", wageIdr: 250000, projectId: 1, shiftStart: "08:00", shiftEnd: "17:00" });
S3.attendance.push({ id: 11, employeeId: 5, type: "masuk", status: "diterima", dateKey: "2026-12-23", time: "07:52", projectId: 1, distanceM: 48, face: 96.8 });
S3.cash.push({ id: 4, employeeId: 5, kind: "kasbon", amountIdr: 50000, note: "", dateKey: "2026-12-23" });
S3.payments.push({ employeeId: 5, period: "2026-12", label: "23 Des" });
S3.users.push({ id: 3, name: "Admin", username: "admin", role: "admin", employeeId: 5, active: true });
const counts = core2.cascadeDeleteEmployee(S3, 4);
assert.strictEqual(S3.employees.length, 1, "pekerja lain tetap");
assert.strictEqual(S3.attendance.length, 1, "absensi pekerja terhapus hilang, yang lain tetap");
assert.strictEqual(S3.cash.length, 1); assert.strictEqual(S3.overtime.length, 0);
assert.strictEqual(S3.payments.length, 1); assert.strictEqual(S3.requests.length, 0);
assert.strictEqual(S3.users.length, 1, "akun karyawan terhubung ikut terhapus");
assert.strictEqual(counts.attendance, 1); assert.strictEqual(counts.users, 1);
core2.cascadeDeleteEmployee(S3, 5);
assert.strictEqual(S3.employees.length, 0, "hapus semua pekerja = kosong");
assert.strictEqual(S3.attendance.length + S3.cash.length + S3.payments.length, 0, "semua log bersih");
assert.strictEqual(S3.users.length, 1, "akun admin tidak ikut terhapus");
assert.strictEqual(S3.users[0].employeeId, null, "tautan admin dilepas");
// Log yatim pekerja yang sudah terhapus sebelumnya (skenario screenshot Yudha)
const S4 = { employees: [], users: [{ id: 1, name: "Admin", username: "admin", role: "admin", employeeId: null, active: true },
  { id: 9, name: "Hantu", username: "hantu", role: "karyawan", employeeId: 99, active: true }],
  attendance: [{ id: 1, employeeId: 99 }, { id: 2, employeeId: 98 }, { id: 3, employeeId: 97 }],
  requests: [{ id: 1, employeeId: 99 }], cash: [{ id: 1, employeeId: 99 }],
  overtime: [], payments: [{ employeeId: 99, period: "2026-12" }] };
const pruned = core2.pruneOrphanLogs(S4);
assert.strictEqual(pruned.total, 7, "3 absensi + 1 pengajuan + 1 kasbon + 1 pembayaran + 1 akun yatim");
assert.strictEqual(S4.attendance.length, 0); assert.strictEqual(S4.users.length, 1);
console.log("SEMUA TES CASCADE LULUS (hapus 1 pekerja, hapus semua, prune log yatim)");

// 7. Wajah + GPS (HADIRKU-FACE-v1): jarak descriptor, EAR kedip, haversine,
//    template ikut terhapus saat pekerja dihapus (cascade).
const core3 = vm.runInNewContext(core + ";({faceDistance,faceSimilarity,haversineM,eyeAspectRatio,cascadeDeleteEmployee})");
const descA = Array.from({length:128},(_,i)=>Math.sin(i)*0.1);
const descSame = descA.map(x=>x+0.001);
const descDiff = Array.from({length:128},(_,i)=>Math.cos(i)*0.3);
assert.ok(core3.faceDistance(descA,descSame) < 0.55, "wajah sama harus di bawah ambang 0,55");
assert.ok(core3.faceDistance(descA,descDiff) > 0.55, "wajah beda harus di atas ambang 0,55");
assert.strictEqual(core3.faceDistance(descA,null), Infinity);
assert.ok(core3.faceSimilarity(0.35) > core3.faceSimilarity(0.8));
const eyeOpen=[{x:0,y:0},{x:2,y:-3},{x:6,y:-3},{x:10,y:0},{x:6,y:3},{x:2,y:3}];
const eyeClosed=[{x:0,y:0},{x:2,y:-0.4},{x:6,y:-0.4},{x:10,y:0},{x:6,y:0.4},{x:2,y:0.4}];
assert.ok(core3.eyeAspectRatio(eyeOpen) > 0.26, "mata terbuka EAR tinggi");
assert.ok(core3.eyeAspectRatio(eyeClosed) < 0.2, "mata terpejam EAR rendah (kedip)");
assert.strictEqual(core3.haversineM(-8.65555,115.15765,-8.65555,115.15765), 0, "titik sama jarak 0");
const dSanur = core3.haversineM(-8.65555,115.15765,-8.67324,115.20338);
assert.ok(dSanur > 4000 && dSanur < 7000, "jarak antar project masuk akal: "+dSanur);
const S5 = { employees:[{id:4,name:"Putu",faceTemplate:descA},{id:5,name:"Budi",faceTemplate:descDiff}],
  attendance:[],requests:[],cash:[],overtime:[],payments:[],users:[] };
core3.cascadeDeleteEmployee(S5,4);
assert.strictEqual(S5.employees.length,1);
assert.strictEqual(S5.employees[0].id,5); assert.ok(!JSON.stringify(S5).includes("Putu"), "pekerja + template wajahnya ikut hilang");
console.log("SEMUA TES LULUS (termasuk wajah: jarak, kedip EAR, GPS haversine, cascade template)");

// 8. GPS fix (HADIRKU-GPS-FIX-v1): titik Mövenpick lama meleset, toleransi akurasi
const core4 = vm.runInNewContext(core + ";({haversineM,gpsVerdict,bestGpsSample,fixKnownProjectCoords})");
// Titik lama seed vs hotel asli (Jl. Wanagiri No.1): ±736 m — penyebab Yudha
// ditolak radius 300 m padahal di dalam hotel.
const dOld = core4.haversineM(-8.78182,115.15838,-8.78575,115.16377);
assert.ok(dOld > 650 && dOld < 850, "titik lama meleset jauh: "+dOld);
assert.strictEqual(core4.haversineM(-8.78575,115.16377,-8.78575,115.16377), 0);
// Di dalam kawasan hotel (geser ~0,0015° ≈ 170 m) masih dalam radius 500
assert.ok(core4.haversineM(-8.78575,115.16377,-8.78440,115.16460) < 500);
// Migrasi hanya titik lama persis; titik custom admin tidak disentuh
const S6={projects:[
  {id:2,name:"Hotel Mövenpick Jimbaran",address:"Jimbaran, Kuta Selatan, Badung",lat:-8.78182,lng:115.15838,radiusM:300},
  {id:9,name:"Hotel Mövenpick Cabang",lat:-8.70000,lng:115.20000,radiusM:150},
  {id:3,name:"Hotel Seminyak",lat:-8.78182,lng:115.15838,radiusM:250}]};
assert.strictEqual(core4.fixKnownProjectCoords(S6),1);
assert.strictEqual(S6.projects[0].lat,-8.78575); assert.strictEqual(S6.projects[0].lng,115.16377);
assert.strictEqual(S6.projects[0].radiusM,500);
assert.strictEqual(S6.projects[1].lat,-8.7,"titik custom tidak diubah");
assert.strictEqual(S6.projects[2].lat,-8.78182,"project lain tidak diubah");
assert.strictEqual(core4.fixKnownProjectCoords(S6),0,"idempoten");
// Toleransi akurasi: jarak 420, akurasi 150, radius 300 -> efektif 270 diterima
let v=core4.gpsVerdict(420,150,300);
assert.strictEqual(v.ok,true); assert.strictEqual(v.effectiveM,270); assert.strictEqual(v.usedTolerance,true);
// Di dalam radius tanpa toleransi
v=core4.gpsVerdict(120,20,300); assert.strictEqual(v.ok,true); assert.strictEqual(v.usedTolerance,false);
// Jauh beneran tetap ditolak; kredit akurasi dibatasi 250 m
v=core4.gpsVerdict(736,40,300); assert.strictEqual(v.ok,false);
v=core4.gpsVerdict(2000,5000,300); assert.strictEqual(v.ok,false,"GPS sangat buruk tidak meloloskan dari jauh");
assert.strictEqual(v.creditM,250); assert.strictEqual(v.lowAccuracy,true);
// Sampel terbaik = akurasi terkecil
assert.strictEqual(core4.bestGpsSample([{accuracy:300},{accuracy:25},{accuracy:90}]).accuracy,25);
assert.strictEqual(core4.bestGpsSample([]),null);
console.log("SEMUA TES GPS LULUS (titik Mövenpick, toleransi akurasi, sampel terbaik)");

// 9. Potongan telat otomatis (ABSEN-TKU-POTONGAN-TELAT-v1):
// per 10 menit Rp20rb, blok ke atas; dihitung dari absensi (anti-dobel).
const core5 = vm.runInNewContext(core + ";({lateSettings,lateDeductionCalc,lateDeductionForAttendance,lateDeductionsFor,cascadeDeleteEmployee})");
const cfg = {lateEnabled:true,lateBlockMin:10,lateFeeIdr:20000,lateToleranceMin:0,lateEffectiveFrom:"2026-12-23"};
assert.strictEqual(core5.lateDeductionCalc(0,cfg).amountIdr,0,"tepat waktu 0");
assert.strictEqual(core5.lateDeductionCalc(-5,cfg).amountIdr,0,"datang awal 0");
assert.strictEqual(core5.lateDeductionCalc(1,cfg).amountIdr,20000,"telat 1 mnt = 1 blok");
assert.strictEqual(core5.lateDeductionCalc(10,cfg).amountIdr,20000,"telat 10 mnt = 1 blok");
assert.strictEqual(core5.lateDeductionCalc(11,cfg).amountIdr,40000,"telat 11 mnt = 2 blok");
assert.strictEqual(core5.lateDeductionCalc(25,cfg).amountIdr,60000,"telat 25 mnt = 3 blok");
assert.strictEqual(core5.lateDeductionCalc(25,{...cfg,lateToleranceMin:5}).amountIdr,40000,"toleransi 5: 20 mnt kena = 2 blok");
assert.strictEqual(core5.lateDeductionCalc(25,{...cfg,lateEnabled:false}).amountIdr,0,"dimatikan admin = 0");
const empTelat={id:4,name:"Putu",shiftStart:"09:00",shiftEnd:"18:00"};
const attTelat={id:50,employeeId:4,type:"masuk",status:"terlambat",dateKey:"2026-12-23",time:"09:25",projectId:1};
let d=core5.lateDeductionForAttendance(attTelat,empTelat,cfg);
assert.strictEqual(d.amountIdr,60000); assert.strictEqual(d.lateMin,25); assert.strictEqual(d.blocks,3);
assert.ok(d.note.includes("Telat 25 menit")&&d.note.includes("3 blok"),"catatan transparan: "+d.note);
assert.strictEqual(core5.lateDeductionForAttendance({...attTelat,time:"09:00",status:"diterima"},empTelat,cfg),null,"tepat waktu tidak ada potongan");
assert.strictEqual(core5.lateDeductionForAttendance({...attTelat,dateKey:"2026-12-22"},empTelat,cfg),null,"sebelum tanggal berlaku tidak kena mundur");
assert.strictEqual(core5.lateDeductionForAttendance({...attTelat,status:"ditolak_luar_radius"},empTelat,cfg),null,"ditolak tidak kena");
assert.strictEqual(core5.lateDeductionForAttendance({...attTelat,type:"pulang"},empTelat,cfg),null,"pulang tidak kena");
// Anti-dobel + perbaikan jam + hapus pekerja
const S7={settings:cfg,employees:[empTelat],users:[],requests:[],cash:[],overtime:[],payments:[],
  attendance:[attTelat,{...attTelat,id:51,time:"09:40"}]};
let list=core5.lateDeductionsFor(S7,"2026-12");
assert.strictEqual(list.length,1,"satu potongan per hari walau absen masuk dobel");
assert.strictEqual(list[0].amountIdr,60000,"dari masuk paling awal 09:25");
S7.attendance[0].time="09:05"; // absensi diperbaiki admin
list=core5.lateDeductionsFor(S7,"2026-12");
assert.strictEqual(list[0].amountIdr,20000,"perbaikan jam mengubah potongan, tidak dobel");
S7.attendance=[]; // absensi dihapus
assert.strictEqual(core5.lateDeductionsFor(S7,"2026-12").length,0,"absensi dihapus = potongan hilang");
S7.attendance=[attTelat];
core5.cascadeDeleteEmployee(S7,4); // pekerja dihapus
assert.strictEqual(core5.lateDeductionsFor(S7,"2026-12").length,0,"pekerja dihapus = potongan hilang");
console.log("SEMUA TES POTONGAN TELAT LULUS (0/1/10/11/25 mnt, toleransi, mati, anti-dobel, perbaikan, hapus)");
