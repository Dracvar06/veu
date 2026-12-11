// The small bridge between the app and whisper.cpp: load a model, turn 16 kHz audio into text.
#include <jni.h>
#include <string>
#include <thread>
#include <algorithm>
#include <android/log.h>
#include "whisper.h"

extern "C" JNIEXPORT jlong JNICALL
Java_io_github_dracvar06_veu_Whisper_load(JNIEnv *env, jobject, jstring path) {
    const char *p = env->GetStringUTFChars(path, nullptr);
    whisper_context_params cp = whisper_context_default_params();
    cp.use_gpu = false;
    whisper_context *ctx = whisper_init_from_file_with_params(p, cp);
    env->ReleaseStringUTFChars(path, p);
    return reinterpret_cast<jlong>(ctx);
}

extern "C" JNIEXPORT void JNICALL
Java_io_github_dracvar06_veu_Whisper_free(JNIEnv *, jobject, jlong ctx) {
    if (ctx) whisper_free(reinterpret_cast<whisper_context *>(ctx));
}

extern "C" JNIEXPORT jstring JNICALL
Java_io_github_dracvar06_veu_Whisper_transcribe(JNIEnv *env, jobject, jlong handle, jfloatArray audio,
                                                jstring language, jstring prompt, jint threads) {
    auto *ctx = reinterpret_cast<whisper_context *>(handle);
    if (!ctx) return env->NewStringUTF("");
    jsize n = env->GetArrayLength(audio);
    jfloat *pcm = env->GetFloatArrayElements(audio, nullptr);
    const char *lang = env->GetStringUTFChars(language, nullptr);
    const char *pr = prompt ? env->GetStringUTFChars(prompt, nullptr) : nullptr;

    whisper_full_params wp = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    wp.n_threads = threads;
    wp.language = lang;
    wp.translate = false;
    wp.no_timestamps = true;
    wp.print_progress = false; wp.print_realtime = false; wp.print_special = false; wp.print_timestamps = false;
    wp.initial_prompt = pr;
    // Whisper normally works on 30 s at a time; a question is a few seconds, so only look at what was said
    // (50 frames a second, plus a little): about 4x faster, and on Eloi's voice the same text as the full window.
    int frames = (int) ((double) n / WHISPER_SAMPLE_RATE * 50.0) + 64;
    wp.audio_ctx = std::min(1500, std::max(256, frames));

    std::string out;
    if (whisper_full(ctx, wp, pcm, n) == 0) {
        for (int i = 0; i < whisper_full_n_segments(ctx); i++) out += whisper_full_get_segment_text(ctx, i);
    }
    env->ReleaseFloatArrayElements(audio, pcm, JNI_ABORT);
    env->ReleaseStringUTFChars(language, lang);
    if (pr) env->ReleaseStringUTFChars(prompt, pr);
    return env->NewStringUTF(out.c_str());
}
