# Native kernel for the Mesh Shatterer addon (GDExtension).
# Build with build.ps1, which fetches godot-cpp and builds debug + release.
cmake_minimum_required(VERSION 3.17)
project(mesh_shatterer LANGUAGES CXX)

add_subdirectory(godot-cpp)

add_library(gams_mesh_shatterer SHARED
    src/register_types.cpp
    src/shatter_kernel.cpp
    src/shatter_kernel.h
)
target_link_libraries(gams_mesh_shatterer PRIVATE godot-cpp)

get_target_property(GODOTCPP_SUFFIX godot-cpp GODOTCPP_SUFFIX)
set(OUTPUT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../addons/gams_godot_advanced_mesh_shatterer/bin")

set_target_properties(gams_mesh_shatterer PROPERTIES
    CXX_STANDARD 17
    CXX_EXTENSIONS OFF
    POSITION_INDEPENDENT_CODE ON
    LIBRARY_OUTPUT_DIRECTORY "$<1:${OUTPUT_DIR}>"
    RUNTIME_OUTPUT_DIRECTORY "$<1:${OUTPUT_DIR}>"
    PDB_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/pdb>"
    PREFIX ""
    OUTPUT_NAME "gams_mesh_shatterer${GODOTCPP_SUFFIX}"
)
