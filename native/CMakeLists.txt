cmake_minimum_required(VERSION 3.25)
project(WifiOwn VERSION 3.0.0 LANGUAGES CXX RC)

find_package(Python3 REQUIRED COMPONENTS Interpreter)
set(ICON_FILE "${CMAKE_CURRENT_BINARY_DIR}/WifiOwn.ico")
add_custom_command(OUTPUT "${ICON_FILE}"
    COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/icon.py" "${ICON_FILE}"
    DEPENDS icon.py ../build_launcher.py)
add_custom_target(wifiown_icon DEPENDS "${ICON_FILE}")
configure_file(resources.rc.in resources.rc @ONLY)

add_executable(WifiOwn WIN32 app.cpp hotspot.cpp store.cpp "${CMAKE_CURRENT_BINARY_DIR}/resources.rc")
add_dependencies(WifiOwn wifiown_icon)

# A Ninja build uses the SDK from the MSVC developer environment.
if(CMAKE_GENERATOR MATCHES "^Ninja" AND DEFINED ENV{WindowsSdkDir} AND DEFINED ENV{WindowsSDKVersion})
    cmake_path(CONVERT "$ENV{WindowsSdkDir}/Include/$ENV{WindowsSDKVersion}/cppwinrt"
        TO_CMAKE_PATH_LIST CPPWINRT_DIR NORMALIZE)
    target_include_directories(WifiOwn SYSTEM PRIVATE "${CPPWINRT_DIR}")
endif()

target_compile_features(WifiOwn PRIVATE cxx_std_20)
target_compile_definitions(WifiOwn PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX _WIN32_WINNT=0x0A00)
target_compile_options(WifiOwn PRIVATE $<$<COMPILE_LANGUAGE:CXX>:/utf-8> $<$<COMPILE_LANGUAGE:CXX>:/W4>)
set_property(TARGET WifiOwn PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
target_link_libraries(WifiOwn PRIVATE windowsapp ole32 oleaut32 uuid shell32 user32 gdi32 advapi32 crypt32 bcrypt iphlpapi wlanapi powrprof)
