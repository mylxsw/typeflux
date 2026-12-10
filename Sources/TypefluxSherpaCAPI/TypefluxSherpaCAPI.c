#include "TypefluxSherpaCAPI.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef const void *(*CreateOfflineRecognizerFn)(const TFSherpaOfflineRecognizerConfig *);
typedef void (*DestroyOfflineRecognizerFn)(const void *);
typedef const void *(*CreateOfflineStreamFn)(const void *);
typedef void (*DestroyOfflineStreamFn)(const void *);
typedef void (*AcceptWaveformOfflineFn)(const void *, int32_t, const float *, int32_t);
typedef void (*DecodeOfflineStreamFn)(const void *, const void *);
typedef const char *(*GetOfflineStreamResultAsJsonFn)(const void *);
typedef void (*DestroyOfflineStreamResultJsonFn)(const char *);
typedef const TFSherpaWave *(*ReadWaveFn)(const char *);
typedef void (*FreeWaveFn)(const TFSherpaWave *);

struct TFSherpaLibrary {
    void *dl_handle;
    CreateOfflineRecognizerFn create_recognizer;
    DestroyOfflineRecognizerFn destroy_recognizer;
    CreateOfflineStreamFn create_stream;
    DestroyOfflineStreamFn destroy_stream;
    AcceptWaveformOfflineFn accept_waveform;
    DecodeOfflineStreamFn decode_stream;
    GetOfflineStreamResultAsJsonFn get_result_json;
    DestroyOfflineStreamResultJsonFn destroy_result_json;
    ReadWaveFn read_wave;
    FreeWaveFn free_wave;
};

struct TFSherpaRecognizerHandle {
    TFSherpaLibrary *lib;
    const void *recognizer;
};

static void write_error(char *buf, int32_t buf_size, const char *message) {
    if (buf == NULL || buf_size <= 0) {
        return;
    }
    snprintf(buf, (size_t)buf_size, "%s", message != NULL ? message : "unknown error");
}

static void *resolve_symbol(
    void *dl_handle,
    const char *symbol_name,
    char *error_buf,
    int32_t error_buf_size
) {
    dlerror();
    void *sym = dlsym(dl_handle, symbol_name);
    if (sym == NULL) {
        const char *err = dlerror();
        char msg[256];
        snprintf(msg, sizeof(msg), "Missing symbol %s: %s", symbol_name, err ? err : "not found");
        write_error(error_buf, error_buf_size, msg);
    }
    return sym;
}

TFSherpaLibrary *tf_sherpa_library_open(
    const char *dylib_path,
    char *error_buf,
    int32_t error_buf_size
) {
    if (dylib_path == NULL || dylib_path[0] == '\0') {
        write_error(error_buf, error_buf_size, "Empty dylib path");
        return NULL;
    }

    dlerror();
    void *dl_handle = dlopen(dylib_path, RTLD_NOW | RTLD_LOCAL);
    if (dl_handle == NULL) {
        const char *err = dlerror();
        write_error(error_buf, error_buf_size, err ? err : "dlopen failed");
        return NULL;
    }

    TFSherpaLibrary *lib = (TFSherpaLibrary *)calloc(1, sizeof(TFSherpaLibrary));
    if (lib == NULL) {
        dlclose(dl_handle);
        write_error(error_buf, error_buf_size, "Out of memory");
        return NULL;
    }

    lib->dl_handle = dl_handle;
    lib->create_recognizer = (CreateOfflineRecognizerFn)resolve_symbol(
        dl_handle, "SherpaOnnxCreateOfflineRecognizer", error_buf, error_buf_size);
    lib->destroy_recognizer = (DestroyOfflineRecognizerFn)resolve_symbol(
        dl_handle, "SherpaOnnxDestroyOfflineRecognizer", error_buf, error_buf_size);
    lib->create_stream = (CreateOfflineStreamFn)resolve_symbol(
        dl_handle, "SherpaOnnxCreateOfflineStream", error_buf, error_buf_size);
    lib->destroy_stream = (DestroyOfflineStreamFn)resolve_symbol(
        dl_handle, "SherpaOnnxDestroyOfflineStream", error_buf, error_buf_size);
    lib->accept_waveform = (AcceptWaveformOfflineFn)resolve_symbol(
        dl_handle, "SherpaOnnxAcceptWaveformOffline", error_buf, error_buf_size);
    lib->decode_stream = (DecodeOfflineStreamFn)resolve_symbol(
        dl_handle, "SherpaOnnxDecodeOfflineStream", error_buf, error_buf_size);
    lib->get_result_json = (GetOfflineStreamResultAsJsonFn)resolve_symbol(
        dl_handle, "SherpaOnnxGetOfflineStreamResultAsJson", error_buf, error_buf_size);
    lib->destroy_result_json = (DestroyOfflineStreamResultJsonFn)resolve_symbol(
        dl_handle, "SherpaOnnxDestroyOfflineStreamResultJson", error_buf, error_buf_size);
    lib->read_wave = (ReadWaveFn)resolve_symbol(
        dl_handle, "SherpaOnnxReadWave", error_buf, error_buf_size);
    lib->free_wave = (FreeWaveFn)resolve_symbol(
        dl_handle, "SherpaOnnxFreeWave", error_buf, error_buf_size);

    if (!lib->create_recognizer || !lib->destroy_recognizer || !lib->create_stream ||
        !lib->destroy_stream || !lib->accept_waveform || !lib->decode_stream ||
        !lib->get_result_json || !lib->destroy_result_json || !lib->read_wave ||
        !lib->free_wave) {
        dlclose(dl_handle);
        free(lib);
        return NULL;
    }

    return lib;
}

void tf_sherpa_library_close(TFSherpaLibrary *lib) {
    if (lib == NULL) {
        return;
    }
    if (lib->dl_handle != NULL) {
        dlclose(lib->dl_handle);
    }
    free(lib);
}

TFSherpaRecognizerHandle *tf_sherpa_recognizer_create(
    TFSherpaLibrary *lib,
    const TFSherpaOfflineRecognizerConfig *config,
    char *error_buf,
    int32_t error_buf_size
) {
    if (lib == NULL || config == NULL) {
        write_error(error_buf, error_buf_size, "Invalid library or config");
        return NULL;
    }

    const void *recognizer = lib->create_recognizer(config);
    if (recognizer == NULL) {
        write_error(error_buf, error_buf_size, "SherpaOnnxCreateOfflineRecognizer returned NULL");
        return NULL;
    }

    TFSherpaRecognizerHandle *handle =
        (TFSherpaRecognizerHandle *)calloc(1, sizeof(TFSherpaRecognizerHandle));
    if (handle == NULL) {
        lib->destroy_recognizer(recognizer);
        write_error(error_buf, error_buf_size, "Out of memory");
        return NULL;
    }

    handle->lib = lib;
    handle->recognizer = recognizer;
    return handle;
}

void tf_sherpa_recognizer_destroy(TFSherpaRecognizerHandle *handle) {
    if (handle == NULL) {
        return;
    }
    if (handle->lib != NULL && handle->recognizer != NULL) {
        handle->lib->destroy_recognizer(handle->recognizer);
    }
    free(handle);
}

char *tf_sherpa_recognizer_decode_wav(
    TFSherpaRecognizerHandle *handle,
    const char *wav_path,
    char *error_buf,
    int32_t error_buf_size
) {
    if (handle == NULL || handle->lib == NULL || handle->recognizer == NULL || wav_path == NULL) {
        write_error(error_buf, error_buf_size, "Invalid recognizer handle or WAV path");
        return NULL;
    }

    TFSherpaLibrary *lib = handle->lib;
    const TFSherpaWave *wave = lib->read_wave(wav_path);
    if (wave == NULL) {
        write_error(error_buf, error_buf_size, "SherpaOnnxReadWave failed to read WAV file");
        return NULL;
    }

    const void *stream = lib->create_stream(handle->recognizer);
    if (stream == NULL) {
        lib->free_wave(wave);
        write_error(error_buf, error_buf_size, "SherpaOnnxCreateOfflineStream returned NULL");
        return NULL;
    }

    lib->accept_waveform(stream, wave->sample_rate, wave->samples, wave->num_samples);
    lib->free_wave(wave);

    lib->decode_stream(handle->recognizer, stream);
    const char *json = lib->get_result_json(stream);
    char *copy = NULL;
    if (json != NULL) {
        copy = strdup(json);
        lib->destroy_result_json(json);
    } else {
        write_error(error_buf, error_buf_size, "SherpaOnnxGetOfflineStreamResultAsJson returned NULL");
    }

    lib->destroy_stream(stream);
    return copy;
}

void tf_sherpa_string_free(char *str) {
    free(str);
}
