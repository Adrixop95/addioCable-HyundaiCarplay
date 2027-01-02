/* Synthetic state transitions and exact history-to-live continuity. */
#include "../diagnostics/voice-session.h"
#include <assert.h>
#include <stdio.h>

static void erased(struct voice_session *s)
{
	assert(s->phase == OFF && !s->cursor && !s->trigger && !s->selected);
	const unsigned char *p = (const unsigned char *)&s->history;
	for (size_t i = 0; i < sizeof s->history; i++) assert(!p[i]);
}

static void feed(struct voice_session *s, int keyword, int activity)
{
	int16_t pcm[BLOCK];
	for (int i = 0; i < BLOCK; i++) pcm[i] = (s->history.end + i) % 31013;
	assert(voice_feed(s, s->grant, s->history.end, pcm, keyword, activity));
}

static void continuity(unsigned ms)
{
	struct voice_session s = {0};
	int16_t packet[PACKET];
	assert(voice_start(&s, 1, 1, KEYWORD, ms));
	for (unsigned i = 0; i < ms / 10 + 3; i++) feed(&s, 0, 1);
	assert(s.phase == LISTENING);
	feed(&s, 1, 0);
	uint64_t trigger = s.trigger;
	for (int i = 0; i < 10; i++) feed(&s, 1, 1);
	assert(s.phase == PENDING && s.trigger == trigger);
	memset(packet, 42, sizeof packet);
	assert(!voice_next(&s, 1, packet));
	for (int i = 0; i < PACKET; i++) assert(!packet[i]);
	uint64_t expected = s.history.end - s.history.capacity + 17;
	assert(voice_request(&s, 1, expected));
	for (int j = 0; j < 500; j++) {
		while (voice_next(&s, 1, packet))
			for (int i = 0; i < PACKET; i++) assert(packet[i] == expected++ % 31013);
		assert(s.phase == DRAINING && s.history.end - expected < PACKET);
		feed(&s, 1, 1);
	}
	voice_stop(&s);
	erased(&s);
	assert(!voice_start(&s, 1, 1, KEYWORD, ms));
}

int main(void)
{
	continuity(2000);
	continuity(5000);
	struct voice_session s = {0};
	int16_t pcm[PACKET] = {1};
	assert(!voice_start(&s, 1, 0, KEYWORD, 2000));
	assert(!voice_start(&s, 2, 1, KEYWORD, 5001));
	assert(!voice_start(&s, 3, 1, 0, 2000));
	assert(!voice_start(&s, 4, 1, KEYWORD, 0));
	assert(!voice_feed(&s, 4, 0, pcm, 1, 1));
	for (unsigned test = 0; test < 11; test++) {
		uint64_t grant = 5 + test;
		assert(voice_start(&s, grant, 1, ACTIVITY, 40));
		feed(&s, 1, 0);
		assert(s.phase == LISTENING);
		if (test == 0) {
			assert(!voice_request(&s, grant, 0));
		} else {
			feed(&s, 0, 1);
			assert(s.phase == PENDING);
			switch (test) {
			case 1: voice_stop(&s); break; /* rejection or preemption */
			case 2: assert(!voice_request(&s, grant - 1, 0)); break;
			case 3: assert(!voice_request(&s, grant, UINT64_MAX)); break;
			case 4: assert(!voice_feed(&s, grant, 0, pcm, 0, 0)); break;
			case 5: assert(!voice_feed(&s, grant - 1, s.history.end, pcm, 0, 0)); break;
			case 6:
			case 7:
				for (int i = 0; i < 3; i++) feed(&s, 0, 0);
				if (test == 6) assert(!voice_request(&s, grant, 0));
				else assert(!voice_feed(&s, grant, s.history.end, pcm, 0, 0));
				break;
			default:
				assert(voice_request(&s, grant, 0));
				if (test == 8) assert(!voice_request(&s, grant, 0));
				if (test == 9) assert(!voice_next(&s, grant - 1, pcm));
				if (test == 10) {
					feed(&s, 0, 0);
					feed(&s, 0, 0);
					assert(!voice_feed(&s, grant, s.history.end, pcm, 0, 0));
				}
			}
		}
		erased(&s);
		assert(!voice_next(&s, grant, pcm));
	}
	puts("PASS: voice session");
}
