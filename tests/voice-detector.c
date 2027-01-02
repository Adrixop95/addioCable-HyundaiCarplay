/* Only locally synthesized inputs. No sound device, files of samples or sockets. */
#include "../diagnostics/voice-detector.c"
#include <assert.h>
#include <espeak-ng/speak_lib.h>
#include <stdio.h>
#include <stdlib.h>

static int16_t speech[22050 * 5];
static size_t length;
static int collect(short *p, int n, espeak_EVENT *events)
{
	(void)events;
	if (p && n > 0) {
		assert((size_t)n <= sizeof speech / sizeof *speech - length);
		memcpy(speech + length, p, n * sizeof *speech);
		length += n;
	}
	return 0;
}

static int16_t sample(unsigned i)
{
	if (i < VOICE_RATE / 2) return 0;
	unsigned t = (i - VOICE_RATE / 2) * 22050;
	unsigned j = t / VOICE_RATE, r = t % VOICE_RATE;
	if (j + 1 >= length) return 0;
	int a = speech[j], b = speech[j + 1];
	return (int16_t)((a * VOICE_RATE + (b - a) * (int)r) / VOICE_RATE);
}

/* Loop back only after a simulated matching request. Check that the encoder
 * takes contiguous 20 ms frames through the transition to live samples. */
static void loopback(struct detector_state *d)
{
	struct voice_session *s = &d->session;
	int err;
	OpusDecoder *dec = opus_decoder_create(VOICE_RATE, 1, &err);
	assert(dec && !err);
	int16_t pcm[PACKET], silence[BLOCK] = {0};
	unsigned char data[VOICE_MAX_PACKET];
	memset(data, 42, sizeof data);
	assert(!detector_packet(d, s->grant, data) && !d->encoder);
	for (int i = 0; i < VOICE_MAX_PACKET; i++) assert(!data[i]);
	uint64_t end = s->history.end;
	assert(detector_request(d, s->grant, 0));
	unsigned packets = 0;
	int audible = 0;
	for (int i = 0; i <= 20; i++) {
		if (i) assert(detector_step(d, s->grant, s->history.end, silence, silence));
		int n;
		while ((n = detector_packet(d, s->grant, data))) {
			assert(n > 0 && opus_decode(dec, data, n, pcm, PACKET, 0) == PACKET);
			for (int j = 0; j < PACKET; j++) if (abs(pcm[j]) > 128) audible = 1;
			packets++;
		}
	}
	assert(audible && packets == (end + 20 * BLOCK) / PACKET);
	voice_clear(data, sizeof data);
	voice_clear(pcm, sizeof pcm);
	opus_decoder_destroy(dec);
	assert(!detector_packet(d, s->grant + 1, data));
	assert(!d->encoder && !d->stream && s->phase == OFF);
}

static int run(const SherpaOnnxKeywordSpotter *model, enum detector selected,
               const char *text, int speed, int echo_only)
{
	struct detector_state d = {0};
	assert(detector_start(&d, model, 1, 1, selected, "en-US", 5000));
	length = 0;
	if (*text) {
		assert(espeak_SetParameter(espeakRATE, speed, 0) == EE_OK);
		assert(espeak_Synth(text, strlen(text) + 1, 0, POS_CHARACTER, 0,
		                    espeakCHARS_UTF8, NULL, NULL) == EE_OK);
		assert(length);
	}
	int16_t mic[BLOCK], ref[BLOCK];
	uint64_t before = 0, after = 0;
	for (unsigned i = 0; i < VOICE_RATE * 3; i += BLOCK) {
		for (int j = 0; j < BLOCK; j++) {
			ref[j] = echo_only ? sample(i + j) : 0;
			mic[j] = echo_only ? (i ? sample(i + j - BLOCK) / 2 : 0) : sample(i + j);
			before += mic[j] * mic[j];
		}
		assert(detector_step(&d, 1, i, mic, ref));
	}
	if (echo_only) {
		for (size_t j = 0; j < d.session.history.end; j++) {
			int x = d.session.history.pcm[j];
			after += x * x;
		}
		assert(before && after < before / 2);
	}
	int triggered = d.session.phase == PENDING;
	printf("%s %s speed=%d echo=%d trigger_ms=%llu\n",
	       selected == KEYWORD ? "keyword" : "activity", text, speed, echo_only,
	       (unsigned long long)d.session.trigger / 16);
	if (triggered && !echo_only) loopback(&d);
	detector_stop(&d);
	voice_clear(speech, sizeof speech);
	return triggered;
}

int main(void)
{
	assert(espeak_Initialize(AUDIO_OUTPUT_SYNCHRONOUS, 0, getenv("ESPEAK_DATA"), 0) == 22050);
	espeak_SetSynthCallback(collect);
	assert(espeak_SetVoiceByName("en-us") == EE_OK);
	const SherpaOnnxKeywordSpotter *model = load_english_model();
	assert(model);
	struct detector_state d = {0};
	assert(!detector_start(&d, model, 1, 0, KEYWORD, "en-US", 5000));
	assert(!detector_start(&d, model, 2, 1, KEYWORD, "de-DE", 5000));
	assert(detector_start(&d, model, 3, 1, KEYWORD, "en-US", 5000));
	assert(!detector_step(&d, 3, 0, speech, NULL) && !d.stream && !d.vad);
	int hits = 0;
	for (int speed = 120; speed <= 180; speed += 5)
		hits += run(model, KEYWORD, "hey siri", speed, 0);
	printf("keyword hits %d/13 (synthetic only)\n", hits);
	assert(hits > 0);
	assert(!run(model, KEYWORD, "", 145, 0));
	assert(!run(model, KEYWORD, "hello there", 145, 0));
	assert(!run(model, KEYWORD, "hey city", 145, 0));
	assert(!run(model, KEYWORD, "hey sirius", 150, 0));
	assert(!run(model, KEYWORD, "hey siri", 145, 1));
	/* Unseen voices and near misses are measurements, not fixed fixtures. */
	const char *voices[] = {"en-us+m3", "en-us+f3"};
	for (int v = 0; v < 2; v++) {
		assert(espeak_SetVoiceByName(voices[v]) == EE_OK);
		int positive = 0, negative = 0;
		for (int speed = 120; speed <= 180; speed += 10) {
			positive += run(model, KEYWORD, "hey siri", speed, 0);
			negative += run(model, KEYWORD, "hey city", speed, 0);
			negative += run(model, KEYWORD, "hey serious", speed, 0);
		}
		printf("%s keyword hits %d/7 near misses accepted %d/14\n", voices[v], positive, negative);
	}
	assert(espeak_SetVoiceByName("en-us") == EE_OK);
	assert(!run(model, ACTIVITY, "", 145, 0));
	assert(run(model, ACTIVITY, "hello there", 145, 0));
	SherpaOnnxDestroyKeywordSpotter(model);
	espeak_Terminate();
	puts("PASS: synthetic voice detector");
}
