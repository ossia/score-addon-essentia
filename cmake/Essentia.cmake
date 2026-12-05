include_guard(GLOBAL)

set(SCORE_ESSENTIA_REVISION "81ad68897f0ff5bd5989c4be83ad222c23de8b85")
set(SCORE_ESSENTIA_SOURCE_DIR "" CACHE PATH
    "Staged source tree of the pinned ossia/essentia fork; empty downloads the archive")

function(_score_essentia_fix_rogue_vector _header)
  file(READ "${_header}" _text)
  if(_text MATCHES "_LIBCPP_ABI_VECTOR_LAYOUT_SIZE_BASED")
    return()
  endif()
  set(_pointers
"    T** start = reinterpret_cast<T**>(this);
    *(start+1) = *start + size;
    *(start+2) = *start + size;
")
  string(FIND "${_text}" "${_pointers}" _at)
  if(_at EQUAL -1)
    message(FATAL_ERROR "Essentia: the libc++ RogueVector::setSize in ${_header} is not the one this fix knows")
  endif()
  string(REPLACE "${_pointers}"
"#if defined(_LIBCPP_ABI_VECTOR_LAYOUT_SIZE_BASED)
    size_t* bounds = reinterpret_cast<size_t*>(this);
    bounds[1] = size;
    bounds[2] = size;
#else
${_pointers}#endif
" _text "${_text}")
  file(WRITE "${_header}" "${_text}")
endfunction()

function(_score_add_essentia)
  include(FetchContent)
  if(SCORE_ESSENTIA_SOURCE_DIR)
    file(REAL_PATH "${SCORE_ESSENTIA_SOURCE_DIR}" _source
      BASE_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}")
  else()
    FetchContent_Declare(score_essentia_source
      URL "https://codeload.github.com/ossia/essentia/tar.gz/${SCORE_ESSENTIA_REVISION}"
      URL_HASH SHA256=c281ced7d12ce5cca48821a7c7a93ff09755565f7f75ea0b50f5598b9667be49
      DOWNLOAD_EXTRACT_TIMESTAMP FALSE)
    FetchContent_MakeAvailable(score_essentia_source)
    file(REAL_PATH "${score_essentia_source_SOURCE_DIR}" _source)
    _score_essentia_fix_rogue_vector("${_source}/src/essentia/roguevector.h")
  endif()
  set(_src "${_source}/src")
  set(_generated "${_source}/score-native")
  include("${_generated}/sources.cmake")

  # Use the lightweight core and bundled helpers, with libossia for FFTs.
  file(GLOB_RECURSE _core LIST_DIRECTORIES FALSE CONFIGURE_DEPENDS "${_src}/essentia/*.cpp")
  list(FILTER _core EXCLUDE REGEX "/(audiocontext|jsonconvert|yamlast)\\.cpp$")
  add_library(score_essentia_native STATIC
    ${_core}
    ${score_essentia_algorithm_sources}
    "${_generated}/essentia_algorithms_reg.cpp"
    "${_src}/3rdparty/spline/splineutil.cpp"
    "${_src}/3rdparty/nnls/nnls.c"
    "${_src}/3rdparty/cephes/bessel/gamma.cpp"
    "${_src}/3rdparty/cephes/bessel/hyperg.cpp"
    "${_src}/3rdparty/cephes/bessel/iv.cpp"
    "${_src}/3rdparty/cephes/bessel/polevl.cpp")
  set_target_properties(score_essentia_native PROPERTIES
    CXX_EXTENSIONS OFF
    POSITION_INDEPENDENT_CODE ON DISABLE_PRECOMPILE_HEADERS ON
    UNITY_BUILD OFF AUTOMOC OFF AUTOUIC OFF AUTORCC OFF)
  target_include_directories(score_essentia_native
    PUBLIC "${_generated}" "${_src}" "${_src}/essentia"
    PRIVATE
      "${_src}/essentia/scheduler" "${_src}/essentia/streaming"
      "${_src}/essentia/streaming/algorithms" "${_src}/essentia/utils"
      "${_src}/3rdparty" "${_src}/3rdparty/spline"
      "${_src}/3rdparty/nnls" "${_src}/3rdparty/cephes/bessel")
  target_compile_definitions(score_essentia_native PRIVATE
    EIGEN_MPL2_ONLY EIGEN_PERMANENTLY_DISABLE_STUPID_WARNINGS)
  if(MSVC)
    target_compile_options(score_essentia_native PRIVATE
      /W2 /bigobj /utf-8 $<$<COMPILE_LANGUAGE:CXX>:/EHsc>)
    if(CMAKE_CXX_COMPILER_ID STREQUAL "MSVC")
      target_compile_options(score_essentia_native PRIVATE $<$<COMPILE_LANGUAGE:CXX>:/permissive->)
    endif()
  elseif(CMAKE_CXX_COMPILER_ID MATCHES "^(GNU|Clang|AppleClang)$")
    target_compile_options(score_essentia_native PRIVATE $<$<COMPILE_LANGUAGE:CXX>:-Wall>)
  endif()

  if(NOT TARGET Eigen3::Eigen)
    find_package(Eigen3 QUIET CONFIG)
    if(TARGET Eigen3::Eigen AND Eigen3_VERSION AND Eigen3_VERSION VERSION_LESS 3.3.4)
      message(FATAL_ERROR "The Essentia DSP profile needs Eigen 3.3.4 or newer (found ${Eigen3_VERSION}).")
    endif()
  endif()
  if(NOT TARGET SampleRate::samplerate)
    find_package(SampleRate QUIET CONFIG)
  endif()
  if(NOT TARGET Eigen3::Eigen OR NOT TARGET SampleRate::samplerate)
    find_package(PkgConfig REQUIRED)
  endif()
  set(_eigen Eigen3::Eigen)
  if(NOT TARGET Eigen3::Eigen)
    pkg_check_modules(SCORE_ESSENTIA_EIGEN REQUIRED IMPORTED_TARGET "eigen3>=3.3.4")
    set(_eigen PkgConfig::SCORE_ESSENTIA_EIGEN)
  endif()
  set(_samplerate SampleRate::samplerate)
  if(NOT TARGET SampleRate::samplerate)
    pkg_check_modules(SCORE_ESSENTIA_SRC REQUIRED IMPORTED_TARGET samplerate)
    set(_samplerate PkgConfig::SCORE_ESSENTIA_SRC)
  endif()

  find_package(Threads REQUIRED)
  target_link_libraries(score_essentia_native PUBLIC ${_eigen} ${_samplerate} Threads::Threads)
  if(TARGET ossia)
    target_link_libraries(score_essentia_native PUBLIC ossia)
  elseif(TARGET ossia::ossia)
    target_link_libraries(score_essentia_native PUBLIC ossia::ossia)
  else()
    # Out-of-tree score add-ons resolve libossia symbols from the score host.
    target_link_libraries(score_essentia_native PRIVATE score_lib_base)
  endif()
  target_compile_features(score_essentia_native PUBLIC cxx_std_20)
  target_compile_definitions(score_essentia_native PUBLIC ESSENTIA_STATIC=1)
  if(WIN32)
    # Match the empty replacement in upstream config.h, including in headers
    # that check OS_WIN32 before they reach config.h.
    target_compile_definitions(score_essentia_native PUBLIC
      OS_WIN32= NOMINMAX WIN32_LEAN_AND_MEAN _USE_MATH_DEFINES)
  endif()
  if(MSVC)
    target_compile_options(score_essentia_native PUBLIC $<$<COMPILE_LANGUAGE:CXX>:/Zc:__cplusplus>)
  endif()
  if(EMSCRIPTEN)
    # Match score's final link so Essentia exceptions can be caught by callers.
    target_compile_options(score_essentia_native PUBLIC $<$<COMPILE_LANGUAGE:CXX>:-fwasm-exceptions>)
    target_link_options(score_essentia_native INTERFACE -fwasm-exceptions)
  endif()
endfunction()

_score_add_essentia()
