project(simtests)

set(PROTEA_TEST_JIT_BACKENDS cached-interp)
if(PROTEA_ENABLE_LLVM_JIT)
    list(APPEND PROTEA_TEST_JIT_BACKENDS llvm-jit)
endif()

add_subdirectory(C)
add_subdirectory(SnippetBased)

if(PROTEA_BUILD_TESTS)
    add_custom_target(${PROJECT_NAME})
    add_dependencies(${PROJECT_NAME} sim c-simtestsimpl snippetbased-simtestsimpl)
endif()
