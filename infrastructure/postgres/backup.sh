#!/bin/sh
# Backup harian PostgreSQL OAMS (format custom pg_dump, bisa di-restore selektif).
# Dijalankan di container `backup` (image postgres) oleh docker-compose.
set -eu

: "${POSTGRES_DB:?POSTGRES_DB wajib diisi}"
: "${POSTGRES_USER:?POSTGRES_USER wajib diisi}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD wajib diisi}"
PGHOST="${PGHOST:-postgres}"
BACKUP_DIR="${BACKUP_DIR:-/backups}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"

# Saat server reboot, Docker menghidupkan ulang container tanpa menegakkan
# `depends_on: condition: service_healthy` (aturan itu hanya berlaku pada
# `docker compose up`). Jadi container ini bisa berjalan ketika Postgres belum
# menerima koneksi. Tunggu sampai siap, lalu ulangi dump bila masih gagal.
READY_TIMEOUT_SECONDS="${READY_TIMEOUT_SECONDS:-300}"
DUMP_ATTEMPTS="${DUMP_ATTEMPTS:-3}"
DUMP_RETRY_SECONDS="${DUMP_RETRY_SECONDS:-60}"

export PGPASSWORD="$POSTGRES_PASSWORD"
mkdir -p "$BACKUP_DIR"

# --- tunggu Postgres menerima koneksi ------------------------------------
waited=0
while ! pg_isready -h "$PGHOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" >/dev/null 2>&1; do
  if [ "$waited" -ge "$READY_TIMEOUT_SECONDS" ]; then
    echo "[backup] $PGHOST belum siap setelah ${READY_TIMEOUT_SECONDS}s, dibatalkan" >&2
    exit 1
  fi
  if [ "$waited" -eq 0 ]; then
    echo "[backup] menunggu $PGHOST siap menerima koneksi..."
  fi
  sleep 5
  waited=$((waited + 5))
done
if [ "$waited" -gt 0 ]; then
  echo "[backup] $PGHOST siap setelah ${waited}s"
fi

# Sisa dump yang gagal di tengah jalan (.part) tidak pernah tersapu retensi;
# buang yang sudah lebih tua dari sehari.
find "$BACKUP_DIR" -name '*.dump.part' -type f -mmin +1440 -delete 2>/dev/null || true

# --- buat dump, ulangi bila gagal ----------------------------------------
attempt=1
while : ; do
  stamp="$(date +%Y%m%d-%H%M)"
  target="$BACKUP_DIR/oams-$stamp.dump"
  tmp="$target.part"

  echo "[backup] $(date -Iseconds) membuat $target (upaya $attempt/$DUMP_ATTEMPTS)"
  if pg_dump -h "$PGHOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc -f "$tmp"; then
    mv "$tmp" "$target"
    break
  fi

  rm -f "$tmp"
  if [ "$attempt" -ge "$DUMP_ATTEMPTS" ]; then
    echo "[backup] gagal setelah $attempt upaya" >&2
    exit 1
  fi
  echo "[backup] gagal, mencoba lagi dalam ${DUMP_RETRY_SECONDS}s" >&2
  attempt=$((attempt + 1))
  sleep "$DUMP_RETRY_SECONDS"
done

# --- retensi --------------------------------------------------------------
# Pola dibatasi pada stempel harian `oams-YYYYMMDD-HHMM.dump` supaya dump
# bernama khusus yang sengaja diletakkan di folder ini (mis. baseline sebelum
# impor data) tidak ikut terhapus.
find "$BACKUP_DIR" -name 'oams-????????-????.dump' -type f -mtime +"$BACKUP_RETENTION_DAYS" -delete

echo "[backup] selesai: $(ls -1 "$BACKUP_DIR"/oams-*.dump 2>/dev/null | wc -l) berkas tersimpan"
