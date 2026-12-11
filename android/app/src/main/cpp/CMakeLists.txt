# Whisper on the phone (optional): whisper.cpp, the same engine Veu uses on the Mac, downloaded once at build time.
cmake_minimum_required(VERSION 3.22)
project(veuwhisper C CXX)
include(FetchContent)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
# Phones from about 2021 on. (The GPU was tried on a Pixel 10: 84 s instead of 6 s, so CPU only.)
set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod+fp16" CACHE STRING "" FORCE)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
FetchContent_Declare(whisper
    URL https://github.com/ggml-org/whisper.cpp/archive/refs/tags/v1.9.6.tar.gz
    URL_HASH SHA256=7ab15dc88022d2425ad94dcffd8abbf1b6d7018089b4e48d6b40780738e0b445)
FetchContent_MakeAvailable(whisper)
add_library(veuwhisper SHARED whisper_jni.cpp)
target_link_libraries(veuwhisper whisper log)
target_link_options(veuwhisper PRIVATE "-Wl,-z,max-page-size=16384")
