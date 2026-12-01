cmake_minimum_required(VERSION 3.22 FATAL_ERROR)

project(protea)

set(TARGET_NAME RISCV)

option(PROTEA_BUILD_TESTS
       "Enable tests build (requires riscv gnu toolchain)" OFF)

option(PROTEA_BUILD_SIM
       "Build the native simulator generator and simulator" ON)

set(PROTEA_BUILD_JIT "" CACHE STRING "JIT backend to build (IR supported)")
if(NOT PROTEA_BUILD_JIT STREQUAL "" AND NOT PROTEA_BUILD_JIT STREQUAL "IR")
  message(FATAL_ERROR "Unsupported JIT backend: ${PROTEA_BUILD_JIT}")
endif()

option(PROTEA_USE_BUNDLER
       "Run the serializers through bundler" OFF)

if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set_property(CACHE CMAKE_INSTALL_PREFIX
               PROPERTY VALUE "${CMAKE_BINARY_DIR}/install")
endif()

find_package(Ruby 3.4.8 REQUIRED)
find_package(Python3 3.12 REQUIRED COMPONENTS Interpreter)
message("Python found: ${Python3_EXECUTABLE}")

include(ExternalProject)
if(PROTEA_BUILD_TESTS OR PROTEA_USE_BUNDLER)
  include(cmake/Bundler.cmake)
endif()
include(cmake/QEMU.cmake)
include(cmake/CompilerOptions.cmake)
include(cmake/CPM.cmake)
include(cmake/CompilerConfig.cmake)

if(PROTEA_BUILD_TESTS)
  enable_testing()
endif()

add_subdirectory(lib)
if(PROTEA_BUILD_SIM)
  add_subdirectory(sim_lib)
  add_subdirectory(sim_gen)
endif()
add_subdirectory(test)
