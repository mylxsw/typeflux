#ifndef TYPEFLUX_SHERPA_C_API_H
#define TYPEFLUX_SHERPA_C_API_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Exact ABI subset from sherpa-onnx v1.12.35 (sherpa-onnx/c-api/c-api.h).
// Loaded dynamically via dlopen at runtime; no link-time dependency on
// libsherpa-onnx-c-api.dylib.

typedef struct TFSherpaFeatureConfig {
    int32_t sample_rate;
    int32_t feature_dim;
} TFSherpaFeatureConfig;

typedef struct TFSherpaHomophoneReplacerConfig {
    const char *dict_dir;
    const char *lexicon;
    const char *rule_fsts;
} TFSherpaHomophoneReplacerConfig;

typedef struct TFSherpaOfflineTransducerModelConfig {
    const char *encoder;
    const char *decoder;
    const char *joiner;
} TFSherpaOfflineTransducerModelConfig;

typedef struct TFSherpaOfflineParaformerModelConfig {
    const char *model;
} TFSherpaOfflineParaformerModelConfig;

typedef struct TFSherpaOfflineNemoEncDecCtcModelConfig {
    const char *model;
} TFSherpaOfflineNemoEncDecCtcModelConfig;

typedef struct TFSherpaOfflineWhisperModelConfig {
    const char *encoder;
    const char *decoder;
    const char *language;
    const char *task;
    int32_t tail_paddings;
    int32_t enable_token_timestamps;
    int32_t enable_segment_timestamps;
} TFSherpaOfflineWhisperModelConfig;

typedef struct TFSherpaOfflineCanaryModelConfig {
    const char *encoder;
    const char *decoder;
    const char *src_lang;
    const char *tgt_lang;
    int32_t use_pnc;
} TFSherpaOfflineCanaryModelConfig;

typedef struct TFSherpaOfflineCohereTranscribeModelConfig {
    const char *encoder;
    const char *decoder;
    const char *language;
    int32_t use_punct;
    int32_t use_itn;
} TFSherpaOfflineCohereTranscribeModelConfig;

typedef struct TFSherpaOfflineFireRedAsrModelConfig {
    const char *encoder;
    const char *decoder;
} TFSherpaOfflineFireRedAsrModelConfig;

typedef struct TFSherpaOfflineFireRedAsrCtcModelConfig {
    const char *model;
} TFSherpaOfflineFireRedAsrCtcModelConfig;

typedef struct TFSherpaOfflineMoonshineModelConfig {
    const char *preprocessor;
    const char *encoder;
    const char *uncached_decoder;
    const char *cached_decoder;
    const char *merged_decoder;
} TFSherpaOfflineMoonshineModelConfig;

typedef struct TFSherpaOfflineTdnnModelConfig {
    const char *model;
} TFSherpaOfflineTdnnModelConfig;

typedef struct TFSherpaOfflineLMConfig {
    const char *model;
    float scale;
} TFSherpaOfflineLMConfig;

typedef struct TFSherpaOfflineSenseVoiceModelConfig {
    const char *model;
    const char *language;
    int32_t use_itn;
} TFSherpaOfflineSenseVoiceModelConfig;

typedef struct TFSherpaOfflineDolphinModelConfig {
    const char *model;
} TFSherpaOfflineDolphinModelConfig;

typedef struct TFSherpaOfflineZipformerCtcModelConfig {
    const char *model;
} TFSherpaOfflineZipformerCtcModelConfig;

typedef struct TFSherpaOfflineWenetCtcModelConfig {
    const char *model;
} TFSherpaOfflineWenetCtcModelConfig;

typedef struct TFSherpaOfflineOmnilingualAsrCtcModelConfig {
    const char *model;
} TFSherpaOfflineOmnilingualAsrCtcModelConfig;

typedef struct TFSherpaOfflineFunASRNanoModelConfig {
    const char *encoder_adaptor;
    const char *llm;
    const char *embedding;
    const char *tokenizer;
    const char *system_prompt;
    const char *user_prompt;
    int32_t max_new_tokens;
    float temperature;
    float top_p;
    int32_t seed;
    const char *language;
    int32_t itn;
    const char *hotwords;
} TFSherpaOfflineFunASRNanoModelConfig;

typedef struct TFSherpaOfflineQwen3ASRModelConfig {
    const char *conv_frontend;
    const char *encoder;
    const char *decoder;
    const char *tokenizer;
    int32_t max_total_len;
    int32_t max_new_tokens;
    float temperature;
    float top_p;
    int32_t seed;
    const char *hotwords;
} TFSherpaOfflineQwen3ASRModelConfig;

typedef struct TFSherpaOfflineMedAsrCtcModelConfig {
    const char *model;
} TFSherpaOfflineMedAsrCtcModelConfig;

typedef struct TFSherpaOfflineModelConfig {
    TFSherpaOfflineTransducerModelConfig transducer;
    TFSherpaOfflineParaformerModelConfig paraformer;
    TFSherpaOfflineNemoEncDecCtcModelConfig nemo_ctc;
    TFSherpaOfflineWhisperModelConfig whisper;
    TFSherpaOfflineTdnnModelConfig tdnn;
    const char *tokens;
    int32_t num_threads;
    int32_t debug;
    const char *provider;
    const char *model_type;
    const char *modeling_unit;
    const char *bpe_vocab;
    const char *telespeech_ctc;
    TFSherpaOfflineSenseVoiceModelConfig sense_voice;
    TFSherpaOfflineMoonshineModelConfig moonshine;
    TFSherpaOfflineFireRedAsrModelConfig fire_red_asr;
    TFSherpaOfflineDolphinModelConfig dolphin;
    TFSherpaOfflineZipformerCtcModelConfig zipformer_ctc;
    TFSherpaOfflineCanaryModelConfig canary;
    TFSherpaOfflineWenetCtcModelConfig wenet_ctc;
    TFSherpaOfflineOmnilingualAsrCtcModelConfig omnilingual;
    TFSherpaOfflineMedAsrCtcModelConfig medasr;
    TFSherpaOfflineFunASRNanoModelConfig funasr_nano;
    TFSherpaOfflineFireRedAsrCtcModelConfig fire_red_asr_ctc;
    TFSherpaOfflineQwen3ASRModelConfig qwen3_asr;
    TFSherpaOfflineCohereTranscribeModelConfig cohere_transcribe;
} TFSherpaOfflineModelConfig;

typedef struct TFSherpaOfflineRecognizerConfig {
    TFSherpaFeatureConfig feat_config;
    TFSherpaOfflineModelConfig model_config;
    TFSherpaOfflineLMConfig lm_config;
    const char *decoding_method;
    int32_t max_active_paths;
    const char *hotwords_file;
    float hotwords_score;
    const char *rule_fsts;
    const char *rule_fars;
    float blank_penalty;
    TFSherpaHomophoneReplacerConfig hr;
} TFSherpaOfflineRecognizerConfig;

typedef struct TFSherpaWave {
    const float *samples;
    int32_t sample_rate;
    int32_t num_samples;
} TFSherpaWave;

typedef struct TFSherpaLibrary TFSherpaLibrary;
typedef struct TFSherpaRecognizerHandle TFSherpaRecognizerHandle;

/// Dynamically loads libsherpa-onnx-c-api.dylib and resolves required symbols.
/// Returns NULL on failure and writes a human-readable message into error_buf.
TFSherpaLibrary *tf_sherpa_library_open(
    const char *dylib_path,
    char *error_buf,
    int32_t error_buf_size
);

/// Closes a previously opened library handle.
void tf_sherpa_library_close(TFSherpaLibrary *lib);

/// Creates a resident offline recognizer using the given configuration.
TFSherpaRecognizerHandle *tf_sherpa_recognizer_create(
    TFSherpaLibrary *lib,
    const TFSherpaOfflineRecognizerConfig *config,
    char *error_buf,
    int32_t error_buf_size
);

/// Destroys a resident offline recognizer.
void tf_sherpa_recognizer_destroy(TFSherpaRecognizerHandle *handle);

/// Decodes a WAV file using the resident recognizer.
/// Returns a newly heap-allocated UTF-8 JSON string (caller must free with
/// tf_sherpa_string_free), or NULL on error.
char *tf_sherpa_recognizer_decode_wav(
    TFSherpaRecognizerHandle *handle,
    const char *wav_path,
    char *error_buf,
    int32_t error_buf_size
);

/// Frees a string returned by tf_sherpa_recognizer_decode_wav.
void tf_sherpa_string_free(char *str);

#ifdef __cplusplus
}
#endif

#endif // TYPEFLUX_SHERPA_C_API_H
