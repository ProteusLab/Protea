project(protea_simgen)

# elfio: ELF Loader Library
CPMAddPackage(
  NAME elfio
  GITHUB_REPOSITORY serge1/ELFIO
  GIT_TAG Release_3.12
  EXCLUDE_FROM_ALL True
  SYSTEM True)

# CLI11: Command Line Input argument parser library
CPMAddPackage(
  NAME CLI11
  GITHUB_REPOSITORY CLIUtils/CLI11
  VERSION 2.5.0
  EXCLUDE_FROM_ALL True
  SYSTEM True)

# fmt: Format Library
CPMAddPackage(
  NAME fmt
  GITHUB_REPOSITORY fmtlib/fmt
  GIT_TAG 12.0.0
  EXCLUDE_FROM_ALL True
  SYSTEM True)

set(PROTEA_SIMGEN_OUTPUT_HEADERS
  cpu_state.hh
  base_exec_engine.hh
  naive_interpreter.hh
  decoder.hh
  isa.hh
  hart.hh
)

set(PROTEA_SIMGEN_OUTPUT_SOURCES
  base_exec_engine.cc
  naive_interpreter.cc
  decoder.cc
  hart.cc
)

set(PROTEA_SIMGEN_OPTIONS)

if(PROTEA_BUILD_JIT STREQUAL "IR")
  include(${protea_SOURCE_DIR}/cmake/IR.cmake)
  list(APPEND PROTEA_SIMGEN_OUTPUT_HEADERS ir_jit.hh)
  list(APPEND PROTEA_SIMGEN_OUTPUT_SOURCES ir_jit.cc)
  set(PROTEA_SIMGEN_OPTIONS --ir-jit)
endif()

set(PROTEA_SIMGEN_OUTPUT_FILES
  ${PROTEA_SIMGEN_OUTPUT_HEADERS}
  ${PROTEA_SIMGEN_OUTPUT_SOURCES}
)

set(IR_YAML_FILE ${protea_irgen_BINARY_DIR}/IR.yaml)

if(PROTEA_USE_BUNDLER)
  set(PROTEA_RUBY_COMMAND ${BUNDLE_PATH} exec ruby)
else()
  set(PROTEA_RUBY_COMMAND
      ${CMAKE_COMMAND} -E env
      "RUBYLIB=${CMAKE_CURRENT_SOURCE_DIR}/..:${CMAKE_CURRENT_SOURCE_DIR}/../lib"
      ${Ruby_EXECUTABLE})
endif()

add_custom_command(
  OUTPUT ${PROTEA_SIMGEN_OUTPUT_FILES}
  COMMAND ${PROTEA_RUBY_COMMAND} ${CMAKE_CURRENT_SOURCE_DIR}/sim_gen.rb
          ${IR_YAML_FILE} ${PROTEA_SIMGEN_OPTIONS}
  DEPENDS protea_irgen
          ${CMAKE_CURRENT_SOURCE_DIR}/sim_gen.rb
          ${CMAKE_CURRENT_SOURCE_DIR}/ExecEngines/ir_jit.rb
          ${protea_SOURCE_DIR}/code_gen/ir_gen.rb
  COMMENT "Running ${PROJECT_NAME}"
)
add_custom_target(${PROJECT_NAME} ALL DEPENDS ${PROTEA_SIMGEN_OUTPUT_FILES})
add_dependencies(${PROJECT_NAME} protea_irgen)

if(PROTEA_USE_BUNDLER)
  add_dependencies(${PROJECT_NAME} bundle-install)
endif()

add_executable(sim ${PROTEA_SIMGEN_OUTPUT_SOURCES} 
  ${protea_simlib_SOURCE_DIR}/elf_loader.cc 
  ${protea_simlib_SOURCE_DIR}/base_jit.cc 
  ${protea_simlib_SOURCE_DIR}/sim.cc 
  ${protea_simlib_SOURCE_DIR}/jit_factory.cc
  ${protea_simlib_SOURCE_DIR}/memory.cc
  ${protea_simlib_SOURCE_DIR}/Target/${TARGET_NAME}/cpu_state_ext.cc)
  
target_include_directories(sim PRIVATE ${CMAKE_CURRENT_BINARY_DIR} ${protea_simlib_SOURCE_DIR})
target_link_libraries(sim elfio CLI11 fmt)
if(PROTEA_BUILD_JIT STREQUAL "IR")
  add_dependencies(sim protea_ir_build)
  target_include_directories(sim SYSTEM PRIVATE "${dstogov_ir_SOURCE_DIR}")
  target_link_libraries(sim
    "${PROTEA_IR_LIBRARY}" "${PROTEA_IR_CAPSTONE_LIBRARY}" ${CMAKE_DL_LIBS} m)
  target_compile_definitions(sim PRIVATE PROTEA_JIT_IR)
endif()
target_compile_features(sim PRIVATE cxx_std_23)
install(TARGETS sim)
