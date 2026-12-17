cmake_minimum_required(VERSION 3.16)
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64" CACHE STRING "Driver architectures")
set(CMAKE_OSX_DEPLOYMENT_TARGET "14.0" CACHE STRING "Minimum macOS")
project(AppShareMicrophone CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
option(APPSHARE_MIC_TEST_ONLY "Build for the disposable interface test" OFF)
set(APPSHARE_HOST_EXECUTABLE "" CACHE FILEPATH "Signed AppShare app or executable allowed to feed the microphone")

if(NOT APPSHARE_MIC_TEST_ONLY)
    if(NOT EXISTS "${APPSHARE_HOST_EXECUTABLE}")
        message(FATAL_ERROR "Set APPSHARE_HOST_EXECUTABLE to the signed AppShare app or executable")
    endif()
    set(APPSHARE_HOST_CERTIFICATE "")
    set(APPSHARE_HOST_TEAM "")
    foreach(arch arm64 x86_64)
        execute_process(COMMAND /usr/bin/codesign --display --verbose=4 --arch ${arch} "${APPSHARE_HOST_EXECUTABLE}"
            RESULT_VARIABLE result ERROR_VARIABLE signing_info)
        if(result EQUAL 0 AND signing_info MATCHES "CDHash=([0-9a-f]+)")
            string(LENGTH "${CMAKE_MATCH_1}" hash_length)
            if(hash_length EQUAL 40)
                set(APPSHARE_HOST_HASH_${arch} "${CMAKE_MATCH_1}")
            endif()
        endif()
        string(REGEX MATCH "(^|\n)Authority=([^\r\n]+)" authority "${signing_info}")
        if(result EQUAL 0 AND CMAKE_MATCH_2 MATCHES "^Apple Development: ")
            string(REGEX MATCH "(^|\n)TeamIdentifier=([A-Z0-9]+)(\r?\n|$)" team_line "${signing_info}")
            set(team "${CMAKE_MATCH_2}")
            string(LENGTH "${team}" team_length)
            if(NOT team_length EQUAL 10 OR NOT signing_info MATCHES "(^|\n)CodeDirectory [^\r\n]+flags=[^\r\n(]+[(][^\r\n)]*runtime")
                message(FATAL_ERROR "Apple Development host must have an Apple team and hardened runtime (${arch})")
            endif()

            # Extract the public certificates embedded in this slice, without consulting a private key.
            string(RANDOM LENGTH 12 ALPHABET 0123456789abcdef certificate_suffix)
            set(certificate_prefix "${CMAKE_CURRENT_BINARY_DIR}/appshare-cert-${certificate_suffix}-")
            execute_process(COMMAND /usr/bin/codesign --display --arch ${arch} "--extract-certificates=${certificate_prefix}"
                "${APPSHARE_HOST_EXECUTABLE}" RESULT_VARIABLE extracted ERROR_QUIET)
            if(extracted EQUAL 0 AND EXISTS "${certificate_prefix}0")
                file(SHA1 "${certificate_prefix}0" fingerprint)
            else()
                set(fingerprint "")
            endif()
            file(GLOB extracted_certificates "${certificate_prefix}*")
            if(extracted_certificates)
                file(REMOVE ${extracted_certificates})
            endif()
            if(NOT fingerprint)
                message(FATAL_ERROR "Could not read the signed host's Apple Development certificate (${arch})")
            endif()
            if(APPSHARE_HOST_CERTIFICATE AND (NOT APPSHARE_HOST_CERTIFICATE STREQUAL fingerprint OR NOT APPSHARE_HOST_TEAM STREQUAL team))
                message(FATAL_ERROR "The AppShare host slices must use the same Apple Development identity")
            endif()
            set(APPSHARE_HOST_CERTIFICATE "${fingerprint}")
            set(APPSHARE_HOST_TEAM "${team}")
        endif()
    endforeach()
    if(NOT APPSHARE_HOST_HASH_arm64 AND NOT APPSHARE_HOST_HASH_x86_64)
        message(FATAL_ERROR "The supplied host has no Apple Silicon or Intel code signing hash")
    endif()
    if(APPSHARE_HOST_CERTIFICATE)
        string(CONCAT APPSHARE_HOST_REQUIREMENT
            "anchor apple generic and identifier \"dev.appshare.mac\""
            " and certificate 1[field.1.2.840.113635.100.6.2.1] exists"
            " and certificate leaf = H\"${APPSHARE_HOST_CERTIFICATE}\""
            " and certificate leaf[subject.OU] = \"${APPSHARE_HOST_TEAM}\""
            " and !entitlement[\"com.apple.security.get-task-allow\"] exists"
            " and !entitlement[\"com.apple.security.cs.disable-library-validation\"] exists"
            " and !entitlement[\"com.apple.security.cs.allow-dyld-environment-variables\"] exists"
            " and !entitlement[\"com.apple.security.cs.allow-unsigned-executable-memory\"] exists"
            " and !entitlement[\"com.apple.security.cs.allow-jit\"] exists"
            " and !entitlement[\"com.apple.security.cs.disable-executable-page-protection\"] exists")
        execute_process(COMMAND /usr/bin/codesign --verify --strict --all-architectures "-R=${APPSHARE_HOST_REQUIREMENT}"
            "${APPSHARE_HOST_EXECUTABLE}" RESULT_VARIABLE verified)
        if(NOT verified EQUAL 0)
            message(FATAL_ERROR "The supplied AppShare host did not satisfy its Apple Development signing requirement")
        endif()
        file(GENERATE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/HostSigningRequirement.hpp"
            CONTENT "constexpr char HostSigningRequirement[] = R\"requirement(${APPSHARE_HOST_REQUIREMENT})requirement\";\n")
    endif()
endif()

include(FetchContent)
set(BUILD_TESTING OFF CACHE BOOL "Build dependency tests")
FetchContent_Declare(libASPL
    GIT_REPOSITORY https://github.com/gavv/libASPL.git
    GIT_TAG 633e0f70203edd87d320fc5a3cae901e1363aac5)
FetchContent_MakeAvailable(libASPL)

add_library(AppShareMicrophone MODULE Driver.cpp)
target_link_libraries(AppShareMicrophone PRIVATE libASPL "-framework CoreFoundation" "-framework Security")
if(APPSHARE_MIC_TEST_ONLY)
    target_compile_definitions(AppShareMicrophone PRIVATE APPSHARE_MIC_TEST_ONLY=1)
elseif(APPSHARE_HOST_CERTIFICATE)
    target_compile_definitions(AppShareMicrophone PRIVATE APPSHARE_HOST_DEVELOPMENT_SIGNED=1)
    target_include_directories(AppShareMicrophone PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
else()
    target_compile_definitions(AppShareMicrophone PRIVATE APPSHARE_HOST_HASH_ARM64="${APPSHARE_HOST_HASH_arm64}"
        APPSHARE_HOST_HASH_INTEL="${APPSHARE_HOST_HASH_x86_64}")
endif()
set_target_properties(AppShareMicrophone PROPERTIES
    BUNDLE TRUE BUNDLE_EXTENSION driver PREFIX "" SUFFIX ""
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist")
add_custom_command(TARGET AppShareMicrophone POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_BUNDLE_DIR:AppShareMicrophone>/Contents/Resources"
    COMMAND ${CMAKE_COMMAND} -E copy "${CMAKE_CURRENT_SOURCE_DIR}/LICENSE-Glass"
        "${CMAKE_CURRENT_SOURCE_DIR}/LICENSE-libASPL" "$<TARGET_BUNDLE_DIR:AppShareMicrophone>/Contents/Resources")

if(NOT APPSHARE_MIC_TEST_ONLY)
    add_custom_command(TARGET AppShareMicrophone POST_BUILD
        COMMAND /usr/bin/codesign --force --sign - --timestamp=none "$<TARGET_BUNDLE_DIR:AppShareMicrophone>"
        COMMAND /usr/bin/codesign --verify --strict "$<TARGET_BUNDLE_DIR:AppShareMicrophone>")
endif()

if(APPSHARE_MIC_TEST_ONLY)
    add_executable(check-microphone Check.cpp)
    target_link_libraries(check-microphone PRIVATE "-framework CoreAudio" "-framework CoreFoundation")
    enable_testing()
    add_test(NAME microphone-driver COMMAND check-microphone "$<TARGET_FILE:AppShareMicrophone>")
endif()
