/* Synthetic bench only. No acquisition, device controls or network.
 * Build with tests/voice-detector.sh. Single thread, one grant per stream. */
#include "voice-session.h"
#include <opus.h>
#include <pocketsphinx/vad.h>
#include <sherpa-onnx/c-api/c-api.h>
#include <speex/speex_echo.h>
#include <speex/speex_preprocess.h>

struct detector_state {
	struct voice_session session;
	const SherpaOnnxOnlineStream *stream;
	const SherpaOnnxKeywordSpotter *spotter;
	ps_vad_t *vad;
	SpeexEchoState *echo;
	SpeexPreprocessState *noise;
	OpusEncoder *encoder;
	unsigned speech_blocks;
};

static const SherpaOnnxKeywordSpotter *load_english_model(void)
{
	/* Run in the GigaSpeech 3.3M model directory. Only this phrase may fire. */
	const char tokens[] = "▁HE Y ▁S I RI\n";
	SherpaOnnxKeywordSpotterConfig cfg = {0};
	cfg.feat_config.sample_rate = VOICE_RATE;
	cfg.feat_config.feature_dim = 80;
	cfg.model_config.transducer.encoder = "encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx";
	cfg.model_config.transducer.decoder = "decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx";
	cfg.model_config.transducer.joiner = "joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx";
	cfg.model_config.tokens = "tokens.txt";
	cfg.model_config.provider = "cpu";
	cfg.model_config.num_threads = 1;
	cfg.keywords_buf = tokens;
	cfg.keywords_buf_size = sizeof tokens - 1;
	cfg.max_active_paths = 12;
	cfg.num_trailing_blanks = 1;
	cfg.keywords_score = 5.0f;
	cfg.keywords_threshold = 0.05f;
	return SherpaOnnxCreateKeywordSpotter(&cfg);
}

static int detector_stop(struct detector_state *d)
{
	voice_stop(&d->session);
	if (d->encoder) opus_encoder_destroy(d->encoder);
	d->encoder = NULL;
	if (d->stream) SherpaOnnxDestroyOnlineStream(d->stream);
	if (d->vad) ps_vad_free(d->vad);
	if (d->noise) speex_preprocess_state_destroy(d->noise);
	if (d->echo) speex_echo_state_destroy(d->echo);
	d->stream = NULL;
	d->spotter = NULL;
	d->vad = NULL;
	d->noise = NULL;
	d->echo = NULL;
	d->speech_blocks = 0;
	return 0;
}

static int detector_start(struct detector_state *d, const SherpaOnnxKeywordSpotter *model,
                          uint64_t grant, int opted_in, enum detector selected,
                          const char *language, unsigned history_ms)
{
	detector_stop(d);
	if (!voice_start(&d->session, grant, opted_in, selected, history_ms) ||
	    !model || !language || strcmp(language, "en-US")) return detector_stop(d);
	d->spotter = model;
	d->stream = SherpaOnnxCreateKeywordStream(model);
	d->vad = ps_vad_init(PS_VAD_MEDIUM_STRICT, VOICE_RATE, 0.01);
	d->echo = speex_echo_state_init(BLOCK, VOICE_RATE / 5);
	d->noise = speex_preprocess_state_init(BLOCK, VOICE_RATE);
	int rate = VOICE_RATE, denoise = 1;
	if (!d->stream || !d->vad || ps_vad_frame_size(d->vad) != BLOCK || !d->echo || !d->noise ||
	    speex_echo_ctl(d->echo, SPEEX_ECHO_SET_SAMPLING_RATE, &rate) ||
	    speex_preprocess_ctl(d->noise, SPEEX_PREPROCESS_SET_DENOISE, &denoise) ||
	    speex_preprocess_ctl(d->noise, SPEEX_PREPROCESS_SET_ECHO_STATE, d->echo))
		return detector_stop(d);
	return 1;
}

/* Mic and reference must be synchronous and exactly 10 ms long. */
static int detector_step(struct detector_state *d, uint64_t grant, uint64_t first,
                         const int16_t *mic, const int16_t *ref)
{
	struct voice_session *s = &d->session;
	if (!mic || !ref || !d->stream || s->phase == OFF || s->grant != grant ||
	    s->history.end != first) return detector_stop(d);
	int16_t clean[BLOCK];
	speex_echo_cancellation(d->echo, mic, ref, clean);
	speex_preprocess_run(d->noise, clean);
	int hit = 0, ok = 1;
	if (s->phase == LISTENING) {
		ps_vad_class_t speech = ps_vad_classify(d->vad, clean);
		if (speech == PS_VAD_ERROR) ok = 0;
		if (speech != PS_VAD_SPEECH) d->speech_blocks = 0;
		else if (d->speech_blocks < 3) d->speech_blocks++;
		float samples[BLOCK];
		for (int i = 0; i < BLOCK; i++) samples[i] = clean[i] / 32768.0f;
		SherpaOnnxOnlineStreamAcceptWaveform(d->stream, VOICE_RATE, samples, BLOCK);
		voice_clear(samples, sizeof samples);
		while (ok && SherpaOnnxIsKeywordStreamReady(d->spotter, d->stream)) {
			SherpaOnnxDecodeKeywordStream(d->spotter, d->stream);
			const SherpaOnnxKeywordResult *r = SherpaOnnxGetKeywordResult(d->spotter, d->stream);
			if (!r) { ok = 0; break; }
			if (r->keyword && !strcmp(r->keyword, "HEY SIRI")) hit = 1;
			SherpaOnnxDestroyKeywordResult(r);
		}
	}
	ok = ok && voice_feed(s, grant, first, clean, hit, d->speech_blocks == 3);
	voice_clear(clean, sizeof clean);
	if (!ok) return detector_stop(d);
	return 1;
}

/* Only the synthetic requester calls this. The stream type, RTP clock and
 * requested history start on a real receiver still need confirmation. */
static int detector_request(struct detector_state *d, uint64_t grant, uint64_t start)
{
	if (!voice_request(&d->session, grant, start)) return detector_stop(d);
	int err;
	d->encoder = opus_encoder_create(VOICE_RATE, 1, OPUS_APPLICATION_VOIP, &err);
	if (!d->encoder || err || opus_encoder_ctl(d->encoder, OPUS_SET_BITRATE(24000)) ||
	    opus_encoder_ctl(d->encoder, OPUS_SET_COMPLEXITY(5))) return detector_stop(d);
	return 1;
}

enum { VOICE_MAX_PACKET = 1275 };
static int detector_packet(struct detector_state *d, uint64_t grant, unsigned char out[VOICE_MAX_PACKET])
{
	if (!out) return detector_stop(d);
	voice_clear(out, VOICE_MAX_PACKET);
	int16_t pcm[PACKET];
	if (!voice_next(&d->session, grant, pcm)) {
		if (d->session.phase == OFF) detector_stop(d);
		return 0;
	}
	int n = d->encoder ? opus_encode(d->encoder, pcm, PACKET, out, VOICE_MAX_PACKET) : 0;
	voice_clear(pcm, sizeof pcm);
	if (n <= 0) {
		voice_clear(out, VOICE_MAX_PACKET);
		return detector_stop(d);
	}
	return n;
}
