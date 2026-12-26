# Builds Bambu Studio's libslic3r for iOS from the unmodified source tree (BBS).
cmake_minimum_required(VERSION 3.20)
set(CMAKE_POLICY_VERSION_MINIMUM 3.5)
project(BambuCoreIOS C CXX OBJCXX)
set(BBS "" CACHE PATH "Bambu Studio source tree")
set(DEPSRC "" CACHE PATH "Helper library sources")
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(LIBDIR ${BBS}/src)
set(LIBDIR_BIN ${CMAKE_CURRENT_BINARY_DIR}/src)
set(SLIC3R_STATIC ON)
set(BBL_RELEASE_TO_PUBLIC 1)  # as BuildMac.sh sets them for release builds
set(BBL_INTERNAL_TESTING 0)
include(${BBS}/version.inc)

# Same compiler settings as Bambu's top-level CMakeLists.txt
add_compile_options(-fsigned-char -w -Werror=return-type)
add_compile_definitions(BOOST_NO_CXX98_FUNCTION_BASE _HAS_AUTO_PTR_ETC=0 _UNICODE UNICODE)
include_directories(${LIBDIR} ${LIBDIR}/libigl)
include_directories(BEFORE SYSTEM ${LIBDIR}/eigen)

function(encoding_check)
endfunction()
function(slic3r_remap_configs)
endfunction()

set(BC system filesystem thread log locale regex chrono atomic date_time iostreams)
find_package(Boost 1.83 CONFIG REQUIRED COMPONENTS ${BC})
add_library(boost_headeronly INTERFACE)
target_compile_definitions(boost_headeronly INTERFACE BOOST_ASIO_DISABLE_KQUEUE)
target_link_libraries(boost_headeronly INTERFACE Boost::boost)
add_library(boost_libs INTERFACE)
target_link_libraries(boost_libs INTERFACE boost_headeronly)
foreach(c ${BC})
  target_link_libraries(boost_libs INTERFACE Boost::${c})
endforeach()
find_package(TBB CONFIG REQUIRED)
find_package(ZLIB REQUIRED)
find_package(PNG REQUIRED)
find_package(EXPAT REQUIRED)
find_package(NLopt CONFIG REQUIRED)
find_package(cereal CONFIG REQUIRED)
if(NOT TARGET cereal::cereal)
  add_library(cereal::cereal INTERFACE IMPORTED)
  target_link_libraries(cereal::cereal INTERFACE cereal)
endif()
if(NOT TARGET NLopt::nlopt)
  add_library(NLopt::nlopt ALIAS nlopt)
endif()
find_library(NOISE_LIB NAMES libnoise_static noise_static REQUIRED)

foreach(d admesh boost clipper clipper2 miniz glu-libtess qhull semver libigl mcut libnest2d)
  add_subdirectory(${LIBDIR}/${d} ${CMAKE_CURRENT_BINARY_DIR}/src/${d})
endforeach()

# Take the source list from Bambu's own CMakeLists.txt
set(L ${LIBDIR}/libslic3r)
file(READ ${L}/CMakeLists.txt _cml)
string(REGEX REPLACE "#[^\n]*" "" _cml "${_cml}")
string(REGEX MATCH "set\\(lisbslic3r_sources([^)]*)\\)" _ "${_cml}")
string(REGEX REPLACE "[ \t\r\n]+" ";" _srcs "${CMAKE_MATCH_1}")
list(FILTER _srcs INCLUDE REGEX "\\.(cpp|c)$")
list(REMOVE_DUPLICATES _srcs)
# Left out: resin-print hollowing (OpenVDB), import/paint/text features that need OpenCASCADE, OpenCV or assimp, external scripts,
# and the encrypted desktop log. stubs/stubs.cpp answers for them.
set(LEFT_OUT SLA/Hollowing.cpp Format/STEP.cpp Format/svg.cpp Format/AssimpImport.cpp TexturePainting.cpp ObjColorUtils.cpp
  TextureToColor/TextureToColor.cpp TextureToColor/ColorUtils.cpp Shape/TextShape.cpp GCode/PostProcessor.cpp LogSink.cpp)
list(REMOVE_ITEM _srcs ${LEFT_OUT})
list(TRANSFORM _srcs PREPEND ${L}/)
set(SLIC3R_BUILD_TIME "ios")
configure_file(${L}/libslic3r_version.h.in ${CMAKE_CURRENT_BINARY_DIR}/gen/libslic3r_version.h @ONLY)
configure_file(${L}/BuildInfo.cpp.in ${CMAKE_CURRENT_BINARY_DIR}/gen/BuildInfo.cpp @ONLY)

set(INC ${CMAKE_CURRENT_SOURCE_DIR}/shim ${CMAKE_CURRENT_BINARY_DIR}/gen)
add_library(libslic3r STATIC ${_srcs} ${L}/MacUtils.mm ${L}/Format/ModelIO.mm ${CMAKE_CURRENT_BINARY_DIR}/gen/BuildInfo.cpp stubs/stubs.cpp stubs/nanosvg.cpp stubs/rgb2hsv.cpp)
set_target_properties(libslic3r PROPERTIES OUTPUT_NAME slic3r)
target_include_directories(libslic3r BEFORE PUBLIC ${INC})
target_include_directories(libslic3r PRIVATE ${L} ${L}/TextureToColor)
target_compile_definitions(libslic3r PUBLIC USE_TBB TBB_USE_CAPTURED_EXCEPTION=0)
target_precompile_headers(libslic3r PRIVATE $<$<COMPILE_LANGUAGE:CXX>:${L}/pchheader.hpp>)
set_source_files_properties(stubs/nanosvg.cpp stubs/rgb2hsv.cpp ${CMAKE_CURRENT_BINARY_DIR}/gen/BuildInfo.cpp PROPERTIES SKIP_PRECOMPILE_HEADERS ON)
set_source_files_properties(${L}/PrintConfig.cpp ${L}/PresetBundle.cpp PROPERTIES COMPILE_OPTIONS -fno-vectorize)

file(GLOB _cgal_inc ${DEPSRC}/cgal/cgal-5.4/*/include)
add_library(cgal_headers INTERFACE)
target_include_directories(cgal_headers SYSTEM INTERFACE ${_cgal_inc})
# No GMP/MPFR (LGPL, and awkward on iOS): CGAL uses Boost.Multiprecision instead.
target_compile_definitions(cgal_headers INTERFACE CGAL_HEADER_ONLY=1 CGAL_DISABLE_GMP=1 CGAL_DISABLE_MPFR=1 CGAL_USE_BOOST_MP=1)
target_link_libraries(cgal_headers INTERFACE Boost::boost)

add_library(libslic3r_cgal STATIC ${L}/CutSurface.cpp ${L}/IntersectionPoints.cpp ${L}/MeshBoolean.cpp ${L}/TryCatchSignal.cpp ${L}/Triangulation.cpp)
set_target_properties(libslic3r_cgal PROPERTIES OUTPUT_NAME slic3r_cgal)
target_include_directories(libslic3r_cgal PRIVATE ${INC} ${L})
set_source_files_properties(${L}/MeshBoolean.cpp PROPERTIES COMPILE_OPTIONS "-include;${CMAKE_CURRENT_SOURCE_DIR}/shim/igl_assign_scalar_nogmp.h")
target_link_libraries(libslic3r_cgal PRIVATE cgal_headers libigl mcut boost_libs TBB::tbb cereal::cereal)

target_link_libraries(libslic3r PUBLIC libnest2d admesh cereal::cereal libigl miniz boost_libs clipper nowide EXPAT::EXPAT
  glu-libtess qhull semver TBB::tbb TBB::tbbmalloc libslic3r_cgal PNG::PNG ZLIB::ZLIB Clipper2 mcut cgal_headers
  ${NOISE_LIB} "-framework Foundation" "-framework ModelIO" "-framework CoreFoundation")
target_include_directories(libslic3r PUBLIC ${CMAKE_PREFIX_PATH}/include ${CMAKE_PREFIX_PATH}/include/libnoise)
# One dynamic library with everything inside; only the C function is visible from outside.
add_library(BambuEngineCore SHARED api/bambu_project.cpp)
target_link_libraries(BambuEngineCore PRIVATE libslic3r)
target_link_options(BambuEngineCore PRIVATE -Wl,-dead_strip -Wl,-exported_symbol,_bp_save_project -Wl,-exported_symbol,_bp_slice_project
  -Wl,-install_name,@rpath/BambuEngineCore.framework/BambuEngineCore)
