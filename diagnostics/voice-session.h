/* Single-owner, offline model for #256. No device, clock or network access.
 * The caller serializes control and audio, and supplies a fresh, increasing
 * grant for every arm. Stop immediately on opt-out or loss of ownership. */
#ifndef VOICE_SESSION_H
#define VOICE_SESSION_H
#define VOICE_HISTORY_FRAMES (5 * 16000)
#include "../vendor/voice_history.h"

enum detector { KEYWORD = 1, ACTIVITY };
enum voice_phase { OFF, LISTENING, PENDING, DRAINING };
enum { VOICE_RATE = 16000, BLOCK = 160, PACKET = 320 };
struct voice_session {
	struct voice_history history;
	uint64_t grant, trigger, cursor;
	enum voice_phase phase;
	enum detector selected;
};

static int voice_stop(struct voice_session *s)
{
	uint64_t last = s->grant;
	voice_clear(s, sizeof *s);
	s->grant = last; /* Reject late grants, including after a reconnect. */
	return 0;
}

/* Detector selection here is local. No wire value is assumed for VAD. */
static int voice_start(struct voice_session *s, uint64_t grant, int opted_in,
                       enum detector selected, unsigned history_ms)
{
	voice_stop(s);
	if (grant <= s->grant) return 0;
	s->grant = grant;
	if (!opted_in || (selected != KEYWORD && selected != ACTIVITY) ||
	    history_ms < 20 || !voice_arm_ms(&s->history, VOICE_RATE, history_ms)) return 0;
	s->phase = LISTENING;
	s->selected = selected;
	return 1;
}

/* Only post-ECNR mono audio. A discontinuity, an expired trigger or a
 * consumer falling behind the ring invalidates the entire grant. */
static int voice_feed(struct voice_session *s, uint64_t grant, uint64_t first,
                      const int16_t *pcm, int keyword, int activity)
{
	struct voice_history *h = &s->history;
	if (s->phase == OFF || s->grant != grant || h->end != first ||
	    !voice_push(h, pcm, BLOCK)) return voice_stop(s);
	if ((s->phase == PENDING && h->end - s->trigger >= h->capacity) ||
	    (s->phase == DRAINING && h->end - s->cursor > h->capacity))
		return voice_stop(s);
	if (s->phase == LISTENING && (s->selected == KEYWORD ? keyword : activity)) {
		s->phase = PENDING;
		s->trigger = h->end; /* exclusive sample index, not an NTP timestamp */
	}
	return 1;
}

/* A detector hit alone cannot authorize a read. Only a matching request
 * can start the one-way cursor. Never clamp an expired range. */
static int voice_request(struct voice_session *s, uint64_t grant, uint64_t start)
{
	if (s->phase != PENDING || grant != s->grant || start >= s->trigger ||
	    s->history.end - start > s->history.capacity) return voice_stop(s);
	s->cursor = start;
	s->phase = DRAINING;
	return 1;
}

static int voice_next(struct voice_session *s, uint64_t grant, int16_t out[PACKET])
{
	if (!out) return voice_stop(s);
	voice_clear(out, PACKET * sizeof *out);
	if (s->phase == OFF || grant != s->grant) return voice_stop(s);
	if (s->phase != DRAINING || s->history.end - s->cursor < PACKET) return 0;
	if (!voice_read(&s->history, s->cursor, out, PACKET)) return voice_stop(s);
	s->cursor += PACKET;
	return 1;
}
#endif
