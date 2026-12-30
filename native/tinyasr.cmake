# TinyASR (Rust, Apache-2.0), built with cargo and linked behind the shim in
# `augustyniak_tinyasr.{h,c}`.
#
# **Pinned by commit**, on the same rule as `AUG_WHISPER_REF`: the library is
# young and its model format has already changed. The model hashes in
# `lib/features/transcription/domain/tinyasr_model.dart` belong to this commit;
# move both together.
#
# A plain variable, not a cache entry: a build directory configured before a
# bump would otherwise keep building the old commit.
set(AUG_TINYASR_REF "c2e03f26442ab2e4b9e14c3919a85eede2f86d84")

find_program(AUG_CARGO cargo HINTS "$ENV{HOME}/.cargo/bin")
set(AUG_CARGO_VERSION "")
if(AUG_CARGO)
  execute_process(COMMAND "${AUG_CARGO}" --version
    OUTPUT_VARIABLE AUG_CARGO_VERSION OUTPUT_STRIP_TRAILING_WHITESPACE)
  string(REGEX MATCH "[0-9]+\\.[0-9]+\\.[0-9]+" AUG_CARGO_VERSION
    "${AUG_CARGO_VERSION}")
endif()
# 1.85 is the first release with the 2024 edition tinyasr is written in; a
# distribution's cargo is often older.
if(NOT AUG_CARGO_VERSION OR AUG_CARGO_VERSION VERSION_LESS 1.85)
  message(WARNING
    "TinyASR is not built: it needs cargo 1.85 or newer (rustup.rs). The app "
    "builds without it and the Models tab says it is unavailable.")
  return()
endif()

# **Not FetchContent.** The repository tracks every language's ~30 MB model
# pack, so a plain clone downloads all of them; a blobless clone followed by a
# checkout of three paths fetches the sources alone. Not `sparse-checkout`,
# whose default mode differs between git versions and can drop `Cargo.toml`.
# The first configure needs the network, nothing at runtime does.
set(AUG_TINYASR_SOURCE "${CMAKE_CURRENT_BINARY_DIR}/tinyasr-src")
set(AUG_TINYASR_STAMP "${CMAKE_CURRENT_BINARY_DIR}/tinyasr-src.ref")
set(AUG_TINYASR_FETCHED "")
if(EXISTS "${AUG_TINYASR_STAMP}")
  file(READ "${AUG_TINYASR_STAMP}" AUG_TINYASR_FETCHED)
endif()
if(NOT AUG_TINYASR_FETCHED STREQUAL AUG_TINYASR_REF)
  find_package(Git REQUIRED)
  file(REMOVE_RECURSE "${AUG_TINYASR_SOURCE}")
  foreach(step
      "clone;--filter=blob:none;--no-checkout;https://github.com/dkaraush/tinyasr.git;${AUG_TINYASR_SOURCE}"
      "-C;${AUG_TINYASR_SOURCE};checkout;${AUG_TINYASR_REF};--;Cargo.toml;src;include")
    execute_process(COMMAND "${GIT_EXECUTABLE}" ${step} RESULT_VARIABLE failed)
    if(failed)
      message(FATAL_ERROR "Could not fetch tinyasr ${AUG_TINYASR_REF}.")
    endif()
  endforeach()
  file(WRITE "${AUG_TINYASR_STAMP}" "${AUG_TINYASR_REF}")
endif()

set(AUG_TINYASR_TARGET "${CMAKE_CURRENT_BINARY_DIR}/tinyasr-target")
set(AUG_TINYASR_ARCHIVE "${AUG_TINYASR_TARGET}/release/libtinyasr.a")
# `--offline` rather than `--locked`: the repository tracks no Cargo.lock, and
# the crate has no dependencies to lock or to download.
# The developer's Rust environment must not leak into a shipped artifact:
# `-C target-cpu=native` is a SIGILL on an older machine, and a build target
# moves the archive. An empty CARGO_ENCODED_RUSTFLAGS also outranks the flags in
# `~/.cargo/config.toml`.
add_custom_command(
  OUTPUT "${AUG_TINYASR_ARCHIVE}"
  COMMAND "${CMAKE_COMMAND}" -E env --unset=CARGO_BUILD_TARGET
    --unset=RUSTFLAGS CARGO_ENCODED_RUSTFLAGS=
    "${AUG_CARGO}" build --release --offline --features c-api --jobs 8
    --manifest-path "${AUG_TINYASR_SOURCE}/Cargo.toml"
    --target-dir "${AUG_TINYASR_TARGET}"
  DEPENDS "${AUG_TINYASR_STAMP}"
  COMMENT "Building tinyasr ${AUG_TINYASR_REF}"
  VERBATIM
)
add_custom_target(aug_tinyasr_archive DEPENDS "${AUG_TINYASR_ARCHIVE}")

add_library(augustyniak_tinyasr SHARED augustyniak_tinyasr.c)
add_dependencies(augustyniak_tinyasr aug_tinyasr_archive)
target_include_directories(augustyniak_tinyasr PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${AUG_TINYASR_SOURCE}/include"
)
target_compile_definitions(augustyniak_tinyasr PRIVATE _POSIX_C_SOURCE=200809L)
target_link_libraries(augustyniak_tinyasr PRIVATE
  "${AUG_TINYASR_ARCHIVE}" pthread dl m)
# Only the shim's three functions leave the library; the Rust archive's symbols
# stay inside it.
target_link_options(augustyniak_tinyasr PRIVATE "-Wl,--exclude-libs,ALL")
set_target_properties(augustyniak_tinyasr PROPERTIES
  C_VISIBILITY_PRESET hidden
  POSITION_INDEPENDENT_CODE ON
)
