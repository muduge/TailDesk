set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_CMAKE_SYSTEM_NAME Android)
set(VCPKG_CMAKE_SYSTEM_VERSION 21)
set(VCPKG_MAKE_BUILD_TRIPLET "--host=aarch64-linux-android")
set(VCPKG_CMAKE_CONFIGURE_OPTIONS -DANDROID_ABI=arm64-v8a)

# Windows 主机上 CMake 找不到 NDK 的汇编器（默认找 `as`，只有 Linux 的 NDK 自带），
# aom 的 enable_language(ASM) 会因此失败。显式指向 NDK 的 clang 包装器。
# Linux CI 的 CMAKE_HOST_WIN32 为假，行为不变。
if(CMAKE_HOST_WIN32 AND DEFINED ENV{ANDROID_NDK_HOME})
  set(_taildesk_ndk_as
      "$ENV{ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/windows-x86_64/bin/aarch64-linux-android21-clang.cmd")
  list(APPEND VCPKG_CMAKE_CONFIGURE_OPTIONS "-DCMAKE_ASM_COMPILER=${_taildesk_ndk_as}")
endif()
