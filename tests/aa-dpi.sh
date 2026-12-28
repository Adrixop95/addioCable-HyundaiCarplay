#!/bin/sh
# tests/aa-dpi.sh - verifies Issue #148 Android Auto display DPI override & unified
# ServiceDiscoveryResponse protobuf rewriter extracted directly from vendor/aawireless.c:
#   - Multi-VideoConfiguration (1920x1080 + 1280x720 + missing-density) 240 -> 160 DPI rewrite
#     preserving real_density (field 9) & all other fields bit-for-bit, with aa_ev=0 and aa_ev=1
#   - Combined EV + DPI rewrite, plus DPI-only fallback when SensorSourceService is absent
#   - Precedence: aa.dpi > ioniqapp/aa_dpi > om/iap2/aa_dpi > display.conf aa_dpi=
#   - Explicit 0 overrides lower-priority files back to stock; out-of-range rejected; cpaac.off bypass
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/vendor/aawireless.c}
CC=${CC:-cc}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

awk '/^\/\* ---- Minimal bounds-checked Protobuf wire reader\/writer ---- \*\// { on = 1 }
     on { print }
     /^\/\* ---- end of Issue #148 DPI \+ unified SDR rewriter ---- \*\// { exit }' "$SRC" > "$TMP/sdr.inc"

for sym in 'aaw_parse_dpi_str(' 'aaw_read_display_conf_dpi(' 'aaw_get_custom_dpi_ex(' 'aaw_rewrite_video_config_dpi(' 'aaw_rewrite_sdr('; do
	grep -qF "$sym" "$TMP/sdr.inc" || fail "missing $sym in extracted sdr.inc"
done

cat > "$TMP/t.c" <<'E2'
#define _GNU_SOURCE
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define CPAAC_RUNDIR "."
#define AAW_CPAAC_OFF_FLAG    "./cpaac.off"
#define AAW_DPI_RUN_FILE      "./aa.dpi"
#define AAW_DPI_IONIQAPP_FILE "./ioniqapp_aa_dpi"
#define AAW_DPI_OM_FILE       "./om_aa_dpi"
#define AAW_DISPLAY_CONF_FILE "./display.conf"
#define AAW_DPI_MIN 80
#define AAW_DPI_MAX 400

static double g_now_ms = 1000.0;
static double aaw_mono_ms(void) { return g_now_ms; }

static int read_small_file(const char *path, char *buf, size_t cap)
{
	FILE *f = fopen(path, "r");
	if (!f) return -1;
	size_t n = fread(buf, 1, cap - 1, f);
	fclose(f);
	buf[n] = '\0';
	while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ' || buf[n - 1] == '\t'))
		buf[--n] = '\0';
	return 0;
}

#include "sdr.inc"

static void wr_file(const char *p, const char *s)
{
	FILE *f = fopen(p, "w");
	assert(f != NULL);
	fputs(s, f);
	fclose(f);
}

static void put_u32(PbBuf *b, uint32_t field, uint64_t val)
{
	pb_buf_tag(b, field, 0);
	pb_buf_varint(b, val);
}

/* Build a realistic Gen5W_L VideoConfiguration */
static void make_vc(PbBuf *out, uint32_t codec_res, uint32_t fps, uint32_t wm, uint32_t hm,
		    int include_density, uint32_t density, uint32_t add_depth, uint32_t par_e4, uint32_t real_density)
{
	pb_buf_init(out);
	put_u32(out, 1, codec_res);
	put_u32(out, 2, fps);
	put_u32(out, 3, wm);
	put_u32(out, 4, hm);
	if (include_density) put_u32(out, 5, density);
	put_u32(out, 6, add_depth);
	put_u32(out, 8, par_e4);
	put_u32(out, 9, real_density);
}

/* Build a ServiceDiscoveryResponse protobuf (without 0x00 0x06 header) */
static void make_sdr(PbBuf *sdr, int include_sss)
{
	pb_buf_init(sdr);

	if (include_sss) {
		/* Service id=2: SensorSourceService with sensor 1 (location) */
		PbBuf sss, s1, svc;
		pb_buf_init(&s1); put_u32(&s1, 1, 1);
		pb_buf_init(&sss); pb_buf_bytes(&sss, 1, s1.data, s1.len);
		pb_buf_init(&svc); put_u32(&svc, 1, 2); pb_buf_bytes(&svc, 2, sss.data, sss.len);
		pb_buf_bytes(sdr, 1, svc.data, svc.len);
		pb_buf_free(&s1); pb_buf_free(&sss); pb_buf_free(&svc);
	}

	/* Service id=3: MediaSinkService (video) with 3 VideoConfigurations */
	PbBuf vc1, vc2, vc3, mss, svc_v;
	make_vc(&vc1, 3, 1, 0, 360, 1, 240, 0, 10000, 167); /* 1920x1080 -> 1920x720 stock 240 DPI */
	make_vc(&vc2, 2, 1, 0,   0, 1, 240, 0, 10000, 167); /* 1280x720 stock 240 DPI */
	make_vc(&vc3, 1, 1, 0,   0, 0,   0, 0, 10000, 167); /* 800x480 without field 5 */
	pb_buf_init(&mss);
	put_u32(&mss, 1, 3); /* MEDIA_CODEC_VIDEO_H264_BP */
	pb_buf_bytes(&mss, 4, vc1.data, vc1.len);
	pb_buf_bytes(&mss, 4, vc2.data, vc2.len);
	pb_buf_bytes(&mss, 4, vc3.data, vc3.len);
	pb_buf_init(&svc_v);
	put_u32(&svc_v, 1, 3);
	pb_buf_bytes(&svc_v, 3, mss.data, mss.len);
	pb_buf_bytes(sdr, 1, svc_v.data, svc_v.len);
	pb_buf_free(&vc1); pb_buf_free(&vc2); pb_buf_free(&vc3); pb_buf_free(&mss); pb_buf_free(&svc_v);

	/* Service id=4: MediaSinkService (audio only, 0 video_configs) must stay intact */
	PbBuf mss_a, svc_a;
	pb_buf_init(&mss_a); put_u32(&mss_a, 1, 1); put_u32(&mss_a, 2, 3);
	pb_buf_init(&svc_a); put_u32(&svc_a, 1, 4); pb_buf_bytes(&svc_a, 3, mss_a.data, mss_a.len);
	pb_buf_bytes(sdr, 1, svc_a.data, svc_a.len);
	pb_buf_free(&mss_a); pb_buf_free(&svc_a);

	/* Top-level scalar field 2 (make = "Hyundai") */
	pb_buf_bytes(sdr, 2, (const uint8_t *)"Hyundai", 7);
}

static void verify_sdr_result(const uint8_t *frame, size_t len, uint64_t want_dpi, int want_ev)
{
	assert(len > 2 && frame[0] == 0x00 && frame[1] == 0x06);
	const uint8_t *p = frame + 2;
	size_t plen = len - 2, pos = 0;
	PbField f;
	int rc;
	int vc_seen = 0;
	int saw_make = 0;
	int saw_s6 = 0, saw_s23 = 0, saw_s25 = 0, saw_fuel_ev = 0;

	while ((rc = pb_next(p, plen, &pos, &f)) > 0) {
		if (f.field == 2 && f.wt == 2) {
			assert(f.blen == 7 && memcmp(f.bytes, "Hyundai", 7) == 0);
			saw_make = 1;
			continue;
		}
		if (f.field != 1 || f.wt != 2) continue;
		size_t spos = 0; PbField sf; int src;
		while ((src = pb_next(f.bytes, f.blen, &spos, &sf)) > 0) {
			if (sf.field == 2 && sf.wt == 2) {
				size_t ppos = 0; PbField pf; int prc;
				while ((prc = pb_next(sf.bytes, sf.blen, &ppos, &pf)) > 0) {
					if (pf.field == 1 && pf.wt == 2) {
						uint32_t st = 0;
						if (aa_parse_sensor_entry_type(pf.bytes, pf.blen, &st) == 0) {
							if (st == 6) saw_s6 = 1;
							if (st == 23) saw_s23 = 1;
							if (st == 25) saw_s25 = 1;
						}
					} else if (pf.field == 3 && pf.wt == 0 && pf.varint == 10) {
						saw_fuel_ev = 1;
					}
				}
				assert(prc == 0);
			} else if (sf.field == 3 && sf.wt == 2) {
				size_t mpos = 0; PbField mf; int mrc;
				while ((mrc = pb_next(sf.bytes, sf.blen, &mpos, &mf)) > 0) {
					if (mf.field == 4 && mf.wt == 2) {
						size_t vpos = 0; PbField vf; int vrc;
						uint64_t got_dens = 0, got_real = 0, got_hm = 999, got_par = 0;
						int dens_count = 0;
						while ((vrc = pb_next(mf.bytes, mf.blen, &vpos, &vf)) > 0) {
							if (vf.field == 4 && vf.wt == 0) got_hm = vf.varint;
							else if (vf.field == 5 && vf.wt == 0) { got_dens = vf.varint; dens_count++; }
							else if (vf.field == 8 && vf.wt == 0) got_par = vf.varint;
							else if (vf.field == 9 && vf.wt == 0) got_real = vf.varint;
						}
						assert(vrc == 0);
						assert(dens_count == 1 && got_dens == want_dpi);
						assert(got_real == 167); /* real_density preserved bit-for-bit */
						assert(got_par == 10000);
						if (vc_seen == 0) assert(got_hm == 360);
						vc_seen++;
					}
				}
				assert(mrc == 0);
			}
		}
		assert(src == 0);
	}
	assert(rc == 0 && saw_make == 1 && vc_seen == 3);
	if (want_ev) {
		assert(saw_s6 && saw_s23 && saw_s25 && saw_fuel_ev);
	} else {
		assert(!saw_s6 && !saw_s23 && !saw_s25 && !saw_fuel_ev);
	}
}

int main(void)
{
	/* 1. DPI config parsing, range validation, precedence, and cpaac.off bypass */
	unlink(AAW_CPAAC_OFF_FLAG); unlink(AAW_DPI_RUN_FILE);
	unlink(AAW_DPI_IONIQAPP_FILE); unlink(AAW_DPI_OM_FILE); unlink(AAW_DISPLAY_CONF_FILE);

	assert(aaw_get_custom_dpi() == 0);

	/* display.conf aa_dpi= with comments & whitespace */
	wr_file(AAW_DISPLAY_CONF_FILE, "# CarPlay panel size\nwidth_mm=292\n  aa_dpi = 180 # Coolwalk\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 180);

	/* om/iap2/aa_dpi overrides display.conf */
	wr_file(AAW_DPI_OM_FILE, "200\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 200);

	/* ioniqapp/aa_dpi overrides om/iap2/aa_dpi */
	wr_file(AAW_DPI_IONIQAPP_FILE, "160\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 160);

	/* /run/iap2bt/aa.dpi overrides all */
	wr_file(AAW_DPI_RUN_FILE, "140\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 140);

	/* Explicit 0 in aa.dpi overrides lower-priority files back to stock 0 */
	wr_file(AAW_DPI_RUN_FILE, "0\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 0);

	/* Out-of-range values (<80 or >400 or garbage) rejected and fall through */
	wr_file(AAW_DPI_RUN_FILE, "79\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 160);
	wr_file(AAW_DPI_RUN_FILE, "401\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 160);
	wr_file(AAW_DPI_RUN_FILE, "bogus\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 160);
	wr_file(AAW_DPI_RUN_FILE, "80\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 80);
	wr_file(AAW_DPI_RUN_FILE, "400\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 400);

	/* cpaac.off bypasses all DPI overrides */
	wr_file(AAW_CPAAC_OFF_FLAG, "1\n");
	g_now_ms += 1500.0;
	assert(aaw_get_custom_dpi() == 0);
	unlink(AAW_CPAAC_OFF_FLAG);

	/* 2. Protobuf ServiceDiscoveryResponse rewrite: DPI-only (do_ev=0) */
	PbBuf sdr;
	make_sdr(&sdr, 1);
	uint8_t conns[2] = { 5, 2 };
	int sch = -1, vcfgs = 0;
	uint8_t *out = NULL; size_t out_len = 0;
	assert(aaw_rewrite_sdr(sdr.data, sdr.len, 0, conns, 0, 160, &sch, &vcfgs, &out, &out_len) == 0);
	assert(sch == -1 && vcfgs == 3 && out != NULL);
	verify_sdr_result(out, out_len, 160, 0);
	free(out);

	/* 3. Protobuf ServiceDiscoveryResponse rewrite: combined EV + DPI (do_ev=1, dpi=160) */
	sch = -1; vcfgs = 0; out = NULL; out_len = 0;
	assert(aaw_rewrite_sdr(sdr.data, sdr.len, 1, conns, 2, 160, &sch, &vcfgs, &out, &out_len) == 0);
	assert(sch == 2 && vcfgs == 3 && out != NULL);
	verify_sdr_result(out, out_len, 160, 1);
	free(out);
	pb_buf_free(&sdr);

	/* 4. Combined EV + DPI when SensorSourceService is absent still emits DPI-patched frame */
	make_sdr(&sdr, 0);
	sch = -1; vcfgs = 0; out = NULL; out_len = 0;
	assert(aaw_rewrite_sdr(sdr.data, sdr.len, 1, conns, 2, 140, &sch, &vcfgs, &out, &out_len) == 0);
	assert(sch == -1 && vcfgs == 3 && out != NULL);
	verify_sdr_result(out, out_len, 140, 0);
	free(out);
	pb_buf_free(&sdr);

	puts("PASS: aa-dpi (multi-VideoConfig 240->160 with/without EV, real_density preserved, precedence, display.conf, cpaac.off)");
	return 0;
}
E2

(cd "$TMP" && "$CC" -Wall -Wextra -Werror -pthread -I. -o t t.c && ./t)
