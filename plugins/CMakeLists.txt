project(protea_plugins)

function(protea_add_plugin name)
  add_library(${name} MODULE ${ARGN})
  target_compile_features(${name} PRIVATE cxx_std_23)
  add_dependencies(${name} sim)
  target_include_directories(${name} PRIVATE
    ${protea_simgen_BINARY_DIR}
    ${protea_simlib_SOURCE_DIR})
  target_link_libraries(${name} PRIVATE fmt)
endfunction()

protea_add_plugin(logger logger.cpp)
