// Follows Plater::export_3mf, Plater::send_gcode and the desktop app's rules for nozzles, flushing and the purge tower.
#include "bambu_project.h"
#include "libslic3r/libslic3r.h"
#include "libslic3r/Utils.hpp"
#include "libslic3r/Log.hpp"
#include "libslic3r/Model.hpp"
#include "libslic3r/PresetBundle.hpp"
#include "libslic3r/FlushVolCalc.hpp"
#include "libslic3r/GCode/WipeTower.hpp"
#include "libslic3r/GCode/ThumbnailData.hpp"
#include "libslic3r/Format/bbs_3mf.hpp"
#include "libslic3r/Print.hpp"
#include "libslic3r/GCode/GCodeProcessor.hpp"
#include <boost/filesystem.hpp>
#include <atomic>
#include <cstdio>
#include <memory>
using namespace Slic3r;
namespace {
struct Fail { int code; std::string text; };
std::unique_ptr<PresetBundle> g_bundle; // loading the profiles is the slow part, so keep them
std::string g_resources;

// As get_min_flush_volumes in Bambu Studio's Plater.cpp.
std::vector<int> min_flush_volumes(const DynamicPrintConfig &c, size_t nozzle) {
    auto floats = [&](const char *k) { auto o = c.option<ConfigOptionFloatsNullable>(k); return o ? o->values : std::vector<double>(); };
    auto nv = c.option<ConfigOptionFloatsNullable>("nozzle_volume");
    int volume = nv ? (int) nv->get_at(nozzle) : 0;
    auto lv = c.option<ConfigOptionInt>("enable_long_retraction_when_cut");
    int level = lv ? lv->value : 0;
    auto ml = c.option<ConfigOptionBoolsNullable>("long_retractions_when_cut");
    bool active = ml && nozzle < ml->values.size() && ml->values[nozzle] == 1;
    auto fd = c.option<ConfigOptionFloats>("filament_diameter")->values;
    auto fdist = floats("filament_retraction_distances_when_cut"), pdist = floats("retraction_distances_when_cut");
    auto fl = c.option<ConfigOptionBoolsNullable>("filament_long_retractions_when_cut");
    double plen = nozzle < pdist.size() ? pdist[nozzle] : 18.;
    std::vector<int> out;
    for (size_t i = 0; i < fd.size(); ++i) {
        int len = level && active ? (int) plen : 0;
        int on = fl && i < fl->values.size() ? fl->values[i] : 0;
        double d = i < fdist.size() ? fdist[i] : 18.;
        if (on == 0) len = 0;
        else if (on == 1 && level == LongRectrationLevel::EnableFilament) len = (int) (std::isnan(d) ? plen : d);
        int v = volume; v -= PI * fd[i] * fd[i] / 4 * len;
        out.push_back(v);
    }
    return out;
}

// As the desktop app's automatic flushing volumes (BambuStudio.cpp, WipeTowerDialog.cpp).
double tower_gap(const DynamicPrintConfig &c, double height);

std::vector<double> flush_matrix(const DynamicPrintConfig &c, const std::vector<std::string> &colors, size_t extruders) {
    size_t n = colors.size();
    std::vector<double> out;
    std::vector<std::array<unsigned, 3>> rgb(n);
    for (size_t i = 0; i < n; ++i) std::sscanf(colors[i].c_str(), "#%2x%2x%2x", &rgb[i][0], &rgb[i][1], &rgb[i][2]);
    auto ids = c.option<ConfigOptionStrings>("filament_ids")->values;
    auto data = c.option<ConfigOptionIntsNullable>("nozzle_flush_dataset");
    auto types = c.option<ConfigOptionEnumsGeneric>("extruder_type")->values;
    auto volumes = c.option<ConfigOptionEnumsGeneric>("nozzle_volume_type")->values;
    for (size_t e = 0; e < extruders; ++e) {
        int idx = c.get_index_for_extruder((int) e + 1, "printer_extruder_id", ExtruderType(types.at(e)), NozzleVolumeType(volumes.at(e)), "printer_extruder_variant");
        int dataset = data && idx >= 0 && idx < (int) data->values.size() ? data->values[idx] : 0;
        auto low = min_flush_volumes(c, e);
        for (size_t a = 0; a < n; ++a) for (size_t b = 0; b < n; ++b) {
            if (a == b) { out.push_back(0.); continue; }
            FlushVolCalculator calc(low[a], g_max_flush_volume, dataset);
            out.push_back(calc.calc_flush_vol(ids.at(a), ids.at(b), 255, rgb[a][0], rgb[a][1], rgb[a][2], 255, rgb[b][0], rgb[b][1], rgb[b][2]));
        }
    }
    return out;
}

// As PartPlateList::set_default_wipe_tower_pos_for_plate: the printer's default corner, pulled back
// onto the plate by the tower's estimated size, then moved clear of the plate's excluded areas.
Vec2d tower_position(const DynamicPrintConfig &c, double height, size_t filaments, size_t extruders, Vec2d &size) {
    const double margin = WIPE_TOWER_MARGIN;
    BoundingBoxf bed(c.option<ConfigOptionPoints>("printable_area")->values);
    auto def = c.option<ConfigOptionPoint>("default_wipe_tower_pos");
    Vec2d f = def ? def->value : Vec2d(0.644, 0.977);
    auto top = [&](const char *k) { double m = 0; for (double v : c.option<ConfigOptionFloats>(k)->values) m = std::max(m, v); return m; };
    double prime = c.option<ConfigOptionEnum<PrimeVolumeMode>>("prime_volume_mode")->value == pvmSaving ? 15. : top("filament_prime_volume");
    double d = top("filament_diameter"), change = top("filament_change_length") * PI * d * d / 4.;
    double volume = prime * (extruders == 2 ? filaments : filaments - 1);
    if (extruders == 2) volume += change * (int) (filaments / 2);
    auto hot = c.option<ConfigOptionBool>("handle_hotend_as_extruder");
    if (hot && hot->value && filaments >= 2) volume += change * (filaments - 1);
    std::vector<int> used; for (size_t i = 1; i <= filaments; ++i) used.push_back((int) i);
    double layer = wipe_tower_estimate_layer_height(c, used), gap = c.option("prime_tower_infill_gap")->getFloat() / 100.;
    double least = WipeTower::get_limit_depth_by_height((float) height);
    if (c.opt_bool("prime_tower_rib_wall")) {
        double by_volume = std::sqrt(volume / layer * gap), depth = std::max(least, by_volume);
        double rib = std::min(c.option("prime_tower_rib_width")->getFloat(), depth / 2);
        depth = rib / std::sqrt(2.) + std::max(depth + c.option("prime_tower_extra_rib_length")->getFloat(), by_volume);
        size = Vec2d(depth, depth);
    } else {
        double w = c.option("prime_tower_width")->getFloat();
        size = Vec2d(w, std::max(least, volume / (layer * w) * gap));
    }
    Vec2d lo(bed.min.x() + margin, bed.min.y() + margin), hi = (bed.max - size - Vec2d(margin, margin)).cwiseMax(lo);
    Vec2d p = Vec2d(f.x() * bed.size().x(), f.y() * bed.size().y()).cwiseMax(lo).cwiseMin(hi);
    const double grow = tower_gap(c, height);
    auto ex = c.option<ConfigOptionPoints>("bed_exclude_area")->values;
    std::vector<BoundingBoxf> bad;
    for (size_t i = 0; i + 3 < ex.size(); i += 4) { BoundingBoxf b(std::vector<Vec2d>(ex.begin() + i, ex.begin() + i + 4)); b.offset(grow); bad.push_back(b); }
    auto hits = [&](Vec2d q) { for (auto &b : bad) if (q.x() < b.max.x() - 1e-3 && q.x() + size.x() > b.min.x() + 1e-3 && q.y() < b.max.y() - 1e-3 && q.y() + size.y() > b.min.y() + 1e-3) return true; return false; };
    if (hits(p)) {
        Vec2d best = p; double cost = 1e9;
        for (auto &b : bad) for (Vec2d q : {Vec2d(b.max.x(), p.y()), Vec2d(b.min.x() - size.x(), p.y()), Vec2d(p.x(), b.max.y()), Vec2d(p.x(), b.min.y() - size.y())})
            if (q == q.cwiseMax(lo).cwiseMin(hi) && !hits(q) && (q - p).norm() < cost) { best = q; cost = (q - p).norm(); }
        p = best;
    }
    return p;
}

double tower_gap(const DynamicPrintConfig &c, double height) {
    double brim = c.option("prime_tower_brim_width")->getFloat();
    if (brim < 0) brim = WipeTower::get_auto_brim_by_height((float) height);
    return 2 * brim + 1.; // WIPE_TOWER_ARRANGE_GAP
}

// Our own rule: if the tower would touch the centered model, slide the model aside by the smallest
// distance that keeps it on the plate, else try the tower in the plate's other corners. Works with
// boxes; when nothing fits, everything stays where it was. spare is kept free all around the model.
bool make_room(ModelObject &o, const BoundingBoxf &bed, Vec2d &tower, const Vec2d &size, double gap, const std::vector<Vec2d> &ex, double spare) {
    BoundingBoxf3 m3 = o.instance_bounding_box(0);
    const double edge = std::max(0., 1. - spare); // the model itself stays 1 mm on the plate
    Vec2d mlo(m3.min.x() - spare, m3.min.y() - spare), mhi(m3.max.x() + spare, m3.max.y() + spare);
    auto meet = [](Vec2d a0, Vec2d a1, Vec2d b0, Vec2d b1) { return (a0.array() < b1.array() - 1e-3).all() && (b0.array() < a1.array() - 1e-3).all(); };
    const Vec2d g(gap, gap);
    if (!meet(mlo, mhi, tower - g, tower + size + g)) return true;
    auto free_of_excluded = [&](Vec2d a0, Vec2d a1) {
        for (size_t i = 0; i + 3 < ex.size(); i += 4) { BoundingBoxf b(std::vector<Vec2d>(ex.begin() + i, ex.begin() + i + 4)); if (meet(a0, a1, b.min, b.max)) return false; }
        return true;
    };
    const double e = WIPE_TOWER_MARGIN; Vec2d hi = bed.max - size - Vec2d(e, e), lo = bed.min + Vec2d(e, e);
    for (Vec2d t : {tower, Vec2d(lo.x(), hi.y()), Vec2d(hi.x(), hi.y()), Vec2d(hi.x(), lo.y()), lo}) {
        Vec2d t0 = t - g, t1 = t + size + g;
        if (!free_of_excluded(t0, t1)) continue;
        double best = 1e9; Vec2d move(0, 0);
        for (Vec2d d : {Vec2d(0, 0), Vec2d(t1.x() - mlo.x(), 0), Vec2d(t0.x() - mhi.x(), 0), Vec2d(0, t1.y() - mlo.y()), Vec2d(0, t0.y() - mhi.y())}) {
            Vec2d a = mlo + d, z = mhi + d;
            if (d.norm() < best && (a.array() >= bed.min.array() + edge).all() && (z.array() <= bed.max.array() - edge).all() && !meet(a, z, t0, t1) && free_of_excluded(a, z)) { best = d.norm(); move = d; }
        }
        if (best < 1e9) { tower = t; o.instances[0]->set_offset(o.instances[0]->get_offset() + Vec3d(move.x(), move.y(), 0)); return true; }
    }
    return false;
}

void picture(const bp_picture &in, ThumbnailData &t) {
    if (!in.rgba) return;
    if (!in.width || !in.height || in.width > 4096 || in.height > 4096) throw Fail{BP_BAD_INPUT, "bad picture size"};
    t.set(in.width, in.height);
    size_t row = size_t(in.width) * 4; // the engine expects the bottom row first
    for (size_t y = 0; y < in.height; ++y) std::copy_n(in.rgba + row * (in.height - 1 - y), row, t.pixels.begin() + row * y);
}

// A model on its plate with every setting chosen, ready to be saved or sliced.
struct Job {
    Model model;
    DynamicPrintConfig cfg;   // as written to the file
    DynamicPrintConfig full;  // as used for slicing
    std::vector<std::string> colors;
    size_t extruders = 1;
    bool groups = false;      // several nozzles, so the engine decides which filament goes to which
    std::string printer_id;
};

void prepare(const bp_project &in, Job &job, std::string &warnings) {
    static const char *paint[] = {"4","8","0C","1C","2C","3C","4C","5C","6C","7C","8C","9C","AC","BC","CC","DC"};
    if (!in.resources_dir || !in.work_dir || !in.output_path || !in.vertices || !in.triangles || !in.colors || !in.printer || !in.nozzle) throw Fail{BP_BAD_INPUT, "missing input"};
    if (!in.vertex_count || !in.triangle_count || in.color_count < 1 || in.color_count > 16) throw Fail{BP_BAD_INPUT, "empty model, or not 1 to 16 colors"};
    std::vector<std::string> &colors = job.colors;
    for (size_t i = 0; i < in.color_count; ++i) {
        std::string s = in.colors[i] ? in.colors[i] : "";
        if (s.size() != 7 || s[0] != '#' || s.find_first_not_of("0123456789abcdefABCDEF", 1) != std::string::npos) throw Fail{BP_BAD_INPUT, "bad color: " + s};
        colors.push_back(s);
    }
    for (size_t i = 0; i < in.vertex_count * 3; ++i) if (!std::isfinite(in.vertices[i])) throw Fail{BP_BAD_INPUT, "vertex is not a number"};
    for (size_t i = 0; i < in.triangle_count * 3; ++i) if (in.triangles[i] >= in.vertex_count) throw Fail{BP_BAD_INPUT, "triangle points at a missing vertex"};
    if (in.triangle_color) for (size_t i = 0; i < in.triangle_count; ++i) if (in.triangle_color[i] >= in.color_count) throw Fail{BP_BAD_INPUT, "triangle uses a missing color"};
    if (in.supports != 0 && in.supports != 1) throw Fail{BP_BAD_INPUT, "supports is neither 0 nor 1"};
    if (!in.top.rgba != !in.pick.rgba) throw Fail{BP_BAD_INPUT, "top and pick pictures only work together"};

    set_logging_level(1);
    // The engine keeps a backup folder per model; clear those of earlier calls.
    { boost::system::error_code ec; boost::filesystem::remove_all(boost::filesystem::path(in.work_dir) / "bamboo_model", ec); }
    set_resources_dir(in.resources_dir); set_data_dir(in.work_dir); set_temporary_dir(in.work_dir);
    if (!g_bundle || g_resources != in.resources_dir) {
        g_bundle.reset(); auto fresh = std::make_unique<PresetBundle>();
        fresh->load_vendor_configs_from_json(std::string(in.resources_dir) + "/profiles", "BBL", PresetBundle::LoadSystem, ForwardCompatibilitySubstitutionRule::Disable);
        g_bundle = std::move(fresh); g_resources = in.resources_dir;
    }
    PresetBundle &b = *g_bundle;
    auto choose = [](PresetCollection &c, const std::string &n) {
        if (!c.find_preset(n, false)) throw Fail{BP_NO_PRESET, "no preset named " + n};
        c.select_preset_by_name(n, true, true);
        if (c.get_selected_preset().name != n) throw Fail{BP_NO_PRESET, "could not select " + n};
    };
    choose(b.printers, std::string(in.printer) + " " + in.nozzle + " nozzle");
    const DynamicPrintConfig &pc = b.printers.get_edited_preset().config;
    choose(b.prints, in.process ? in.process : pc.opt_string("default_print_profile"));
    // Changed on the working copy of the preset, as in the desktop app; the next call's choose() puts the preset back.
    if (in.supports) {
        DynamicPrintConfig &print = b.prints.get_edited_preset().config;
        print.option<ConfigOptionBool>("enable_support", true)->value = true;
        print.option<ConfigOptionEnum<SupportType>>("support_type", true)->value = stTreeAuto;
    }
    std::string filament = in.filament ? in.filament : pc.option<ConfigOptionStrings>("default_filament_profile")->values.at(0);
    choose(b.filaments, filament);
    size_t n = colors.size(), &extruders = job.extruders; extruders = pc.option<ConfigOptionFloatsNullable>("nozzle_diameter")->values.size();
    b.filament_presets.assign(n, filament);
    b.project_config.option<ConfigOptionStrings>("filament_colour", true)->values = colors;
    // The default is the Cool Plate, whose bed is too cold for the textured plate that the app names.
    b.project_config.option<ConfigOptionEnum<BedType>>("curr_bed_type", true)->value = btPTE;
    // Resets every nozzle setting to what this printer ships with, racks of nozzles included.
    b.nozzle_inventory.select_printer(b.printers);
    b.update_multi_material_filament_presets();
    b.project_config.option<ConfigOptionFloats>("flush_volumes_matrix", true)->values.assign(n * n * extruders, 0.);
    b.project_config.option<ConfigOptionFloats>("flush_volumes_matrix")->values = flush_matrix(b.full_config(), colors, extruders);

    indexed_triangle_set its;
    its.vertices.reserve(in.vertex_count); its.indices.reserve(in.triangle_count);
    for (size_t i = 0; i < in.vertex_count; ++i) its.vertices.emplace_back(in.vertices[3 * i], in.vertices[3 * i + 1], in.vertices[3 * i + 2]);
    for (size_t i = 0; i < in.triangle_count; ++i) its.indices.emplace_back((int) in.triangles[3 * i], (int) in.triangles[3 * i + 1], (int) in.triangles[3 * i + 2]);
    Model &model = job.model;
    ModelObject *o = model.add_object();
    o->name = in.object_name ? in.object_name : "Model";
    ModelVolume *v = o->add_volume(TriangleMesh(std::move(its)));
    v->name = o->name;
    if (int open = v->mesh().stats().open_edges) warnings += "The model's surface isn't closed (" + std::to_string(open) + " open edges). Bambu Studio may offer to repair it.\n";
    if (n > 1) {
        std::vector<bool> used(n, false);
        if (in.triangle_color) for (size_t i = 0; i < in.triangle_count; ++i) used[in.triangle_color[i]] = true; else used[0] = true;
        for (size_t i = 0; i < n; ++i) if (!used[i]) warnings += "Color " + std::to_string(i + 1) + " (" + colors[i] + ") isn't used on the model.\n";
    }
    o->config.set_key_value("extruder", new ConfigOptionInt(1));
    if (n > 1 && in.triangle_color) {
        for (size_t i = 0; i < in.triangle_count; ++i) v->mmu_segmentation_facets.set_triangle_from_string((int) i, paint[in.triangle_color[i]]);
        v->mmu_segmentation_facets.shrink_to_fit();
        v->mmu_segmentation_facets.touch(); // else the engine doesn't count the painted colors, and leaves out the purge tower
    }
    BoundingBoxf bed(pc.option<ConfigOptionPoints>("printable_area")->values);
    o->add_instance(); o->center_around_origin();
    o->instances[0]->set_offset(Vec3d(bed.center().x(), bed.center().y(), 0)); o->ensure_on_bed();
    Vec3d dim = o->instance_bounding_box(0).size();
    double height = dim.z(), room = pc.option("printable_height")->getFloat();
    if (dim.x() > bed.size().x() || dim.y() > bed.size().y() || height > room) {
        char m[200]; std::snprintf(m, sizeof m, "the model is %.0f x %.0f x %.0f mm, the printer has room for %.0f x %.0f x %.0f mm", dim.x(), dim.y(), height, bed.size().x(), bed.size().y(), room);
        throw Fail{BP_TOO_BIG, m};
    }

    // Tree supports don't know about the purge tower. In trials they stood 0 to 5 mm outside models up to 135 mm tall and
    // 0 to 32 mm outside taller ones, so this covers most but not all. Take less if there isn't more.
    const double want = in.supports ? std::min(25., 5. + height / 10.) : 0.;
    double spare = want; bool fits = true;
    if (n > 1) {
        Vec2d size, pos = tower_position(b.full_config(), height, n, extruders, size);
        const double gap = tower_gap(b.full_config(), height);
        const auto &excluded = pc.option<ConfigOptionPoints>("bed_exclude_area")->values;
        while (!(fits = make_room(*o, bed, pos, size, gap, excluded, spare)) && spare > 0.) spare = std::max(0., spare - 1.);
        if (!fits)
            warnings += "The model leaves little room for the purge tower. Check in Bambu Studio that they don't touch.\n";
        b.project_config.option<ConfigOptionFloats>("wipe_tower_x", true)->values = {pos.x()};
        b.project_config.option<ConfigOptionFloats>("wipe_tower_y", true)->values = {pos.y()};
    }
    if (in.supports && fits) {
        BoundingBoxf3 m = o->instance_bounding_box(0);
        double side = std::min({spare, m.min.x() - bed.min.x(), m.min.y() - bed.min.y(), bed.max.x() - m.max.x(), bed.max.y() - m.max.y()});
        if (side < want / 2) warnings += std::string("There is little room for supports around the model. Check in Bambu Studio that they stay on the plate") + (n > 1 ? " and don't touch the purge tower.\n" : ".\n");
    }
    auto most = pc.option<ConfigOptionIntsNullable>("extruder_max_nozzle_count");
    job.groups = extruders > 1 || (most && std::any_of(most->values.begin(), most->values.end(), [](int v) { return v > 1; }));
    if (job.groups) { // as build_plate_apply_config in Plater.cpp
        std::vector<int> maps(n, 1), volumes = b.get_default_nozzle_volume_types_for_filaments(maps);
        job.full = b.full_config(false, maps, volumes);
        job.full.option<ConfigOptionInts>("filament_map", true)->values = maps;
        job.full.option<ConfigOptionInts>("filament_volume_map", true)->values = volumes;
        job.full.option<ConfigOptionEnum<FilamentMapMode>>("filament_map_mode", true)->value = fmmAutoForFlush;
    } else job.full = b.full_config();
    job.cfg = b.full_config_for_3mf();
    for (auto &d : job.cfg.option<ConfigOptionStrings>("filament_diameter_map", true)->values) d = job.cfg.opt_string("printer_variant");
    job.printer_id = b.printers.get_edited_preset().get_printer_type(&b);
}

struct Plates { // owns the one plate of the file
    PlateDataPtrs list{new PlateData()};
    ~Plates() { release_PlateData_list(list); }
    PlateData &one() { return *list[0]; }
};

void describe(PlateData &pd, const Job &job) {
    pd.plate_index = 0;
    pd.filament_maps.assign(job.colors.size(), 1);
    pd.printer_model_id = job.printer_id;
    pd.nozzle_diameters = job.cfg.opt_serialize("nozzle_diameter");
    pd.objects_and_instances.emplace_back(0, 0);
}

// The markers the desktop app sets, so that the plate lists its pictures.
void add_pictures(ThumbnailData (&t)[4], PlateData &pd, StoreParams &p) {
    if (t[0].is_valid()) { p.thumbnail_data = {&t[0]}; pd.plate_thumbnail.load_from(t[0]); }
    if (t[1].is_valid()) { p.no_light_thumbnail_data = {&t[1]}; pd.no_light_thumbnail_file = "valid_no_light"; }
    if (t[2].is_valid()) { p.top_thumbnail_data = {&t[2]}; p.pick_thumbnail_data = {&t[3]}; pd.top_file = "valid_top"; pd.pick_file = "valid_pick"; }
}

void save(const bp_project &in, std::string &warnings) {
    Job job; prepare(in, job, warnings);
    ThumbnailData t[4];
    picture(in.plate, t[0]); picture(in.no_light, t[1]); picture(in.top, t[2]); picture(in.pick, t[3]);
    Plates plates; describe(plates.one(), job);
    StoreParams p;
    add_pictures(t, plates.one(), p);
    p.path = in.output_path; p.model = &job.model; p.plate_data_list = plates.list; p.config = &job.cfg;
    p.project_presets = g_bundle->get_current_project_embedded_presets();
    p.strategy = SaveStrategy::Silence | SaveStrategy::SplitModel | SaveStrategy::ShareMesh | SaveStrategy::Zip64;
    if (!store_bbs_3mf(p)) throw Fail{BP_SAVE_FAILED, "the engine could not write the project"};
}

// Our own drawing of the model for the file's pictures, since the desktop app's needs OpenGL.
enum class View { Lit, Flat, Top, Pick };
void draw(const Job &job, const bp_project &in, View view, ThumbnailData &out) {
    const int side = 512, scale = 2, w = side * scale;
    std::vector<std::array<float, 3>> rgb;
    for (auto &c : job.colors) { unsigned r, g, b; std::sscanf(c.c_str(), "#%2x%2x%2x", &r, &g, &b); rgb.push_back({r / 255.f, g / 255.f, b / 255.f}); }
    const unsigned id = (unsigned) job.model.objects[0]->instances[0]->id().id; // the printer finds the part by this color
    const bool above = view == View::Top || view == View::Pick;
    Vec3d eye(0, 0, 1), right(1, 0, 0);
    if (!above) { eye = Vec3d(-1, -1, 1).normalized(); right = Vec3d(1, -1, 0).normalized(); }
    const Vec3d up = eye.cross(right);
    const Transform3d place = job.model.objects[0]->instances[0]->get_matrix() * job.model.objects[0]->volumes[0]->get_matrix();
    const auto &its = job.model.objects[0]->volumes[0]->mesh().its;
    std::vector<Vec3f> at(its.vertices.size());
    Vec2d lo(1e9, 1e9), hi(-1e9, -1e9);
    for (size_t i = 0; i < at.size(); ++i) {
        Vec3d p = place * its.vertices[i].cast<double>(), q(p.dot(right), p.dot(up), p.dot(eye));
        at[i] = q.cast<float>(); lo = lo.cwiseMin(q.head<2>()); hi = hi.cwiseMax(q.head<2>());
    }
    if (above) { // the whole plate, so that both pictures line up with it
        BoundingBoxf bed(job.full.option<ConfigOptionPoints>("printable_area")->values); lo = bed.min; hi = bed.max;
    }
    const double zoom = w * (above ? 1. : 0.8) / std::max(1e-3, std::max(hi.x() - lo.x(), hi.y() - lo.y()));
    const Vec2d mid = (lo + hi) / 2;
    for (auto &p : at) { p.x() = float((p.x() - mid.x()) * zoom + w / 2.); p.y() = float((p.y() - mid.y()) * zoom + w / 2.); }
    std::vector<float> depth(size_t(w) * w, -1e9f), pixels(size_t(w) * w * 3, 0.f);
    const Vec3f lamp = (eye + 0.9 * up - 0.5 * right).normalized().cast<float>();
    const Eigen::Matrix3f turn = place.linear().cast<float>();
    for (size_t i = 0; i < its.indices.size(); ++i) {
        const auto &f = its.indices[i];
        Vec3f a = at[f[0]], b = at[f[1]], c = at[f[2]];
        float area = (b.x() - a.x()) * (c.y() - a.y()) - (b.y() - a.y()) * (c.x() - a.x());
        if (std::abs(area) < 1e-9f) continue;
        std::array<float, 3> color = view == View::Pick ? std::array<float, 3>{(id & 255) / 255.f, (id >> 8 & 255) / 255.f, (id >> 16 & 255) / 255.f}
                                                        : rgb[in.triangle_color ? in.triangle_color[i] : 0];
        if (view == View::Lit || view == View::Top) {
            Vec3f n = turn * (its.vertices[f[1]] - its.vertices[f[0]]).cross(its.vertices[f[2]] - its.vertices[f[0]]);
            float light = 0.5f + 0.5f * std::max(0.f, n.normalized().dot(lamp));
            for (float &v : color) v = std::min(1.f, (v * 0.92f + 0.08f) * light);
        }
        int x0 = std::max(0, (int) std::floor(std::min({a.x(), b.x(), c.x()}))), x1 = std::min(w - 1, (int) std::ceil(std::max({a.x(), b.x(), c.x()})));
        int y0 = std::max(0, (int) std::floor(std::min({a.y(), b.y(), c.y()}))), y1 = std::min(w - 1, (int) std::ceil(std::max({a.y(), b.y(), c.y()})));
        for (int y = y0; y <= y1; ++y) for (int x = x0; x <= x1; ++x) {
            float px = x + 0.5f, py = y + 0.5f;
            float u = ((b.x() - px) * (c.y() - py) - (b.y() - py) * (c.x() - px)) / area, v = ((c.x() - px) * (a.y() - py) - (c.y() - py) * (a.x() - px)) / area, z = 1 - u - v;
            if (u < 0 || v < 0 || z < 0) continue;
            float d = u * a.z() + v * b.z() + z * c.z(); size_t k = size_t(y) * w + x;
            if (d <= depth[k]) continue;
            depth[k] = d; for (int j = 0; j < 3; ++j) pixels[3 * k + j] = color[j];
        }
    }
    out.set(side, side); // the bottom row comes first, as in OpenGL
    for (int y = 0; y < side; ++y) for (int x = 0; x < side; ++x) {
        float sum[3] = {0, 0, 0}; int hit = 0;
        for (int j = 0; j < scale; ++j) for (int i = 0; i < scale; ++i) {
            size_t k = size_t(y * scale + j) * w + x * scale + i;
            if (depth[k] < -1e8f || (view == View::Pick && hit)) continue; // no mixed colors in the pick picture
            ++hit; for (int c = 0; c < 3; ++c) sum[c] += pixels[3 * k + c];
        }
        unsigned char *q = &out.pixels[(size_t(y) * side + x) * 4];
        for (int c = 0; c < 3; ++c) q[c] = hit ? (unsigned char) std::lround(255 * sum[c] / hit) : 0;
        q[3] = view == View::Pick ? (hit ? 255 : 0) : (unsigned char) (255 * hit / (scale * scale));
    }
}

// Where things lie on the first layer, as Plater::priv::generate_first_layer_bbox.
PlateBBoxData first_layer(const Print &print, const GCodeProcessorResult &result) {
    PlateBBoxData out; BoundingBoxf all; BBoxData d;
    out.first_extruder = print.get_tool_ordering().first_extruder();
    out.bed_type = bed_type_to_gcode_string(print.config().curr_bed_type.value);
    out.first_layer_time = result.initial_layer_time;
    out.nozzle_diameter = float(print.config().nozzle_diameter.get_at(0));
    auto add = [&](BoundingBoxf b) { all.merge(b); d.bbox = {b.min.x(), b.min.y(), b.max.x(), b.max.y()}; out.bbox_objs.push_back(d); };
    for (auto *o : print.objects()) {
        auto b = unscaled(o->get_first_layer_bbox(d.area, d.layer_height, d.name));
        d.area *= SCALING_FACTOR * SCALING_FACTOR; d.id = o->id().id; add(BoundingBoxf(b.min, b.max));
    }
    if (print.has_wipe_tower()) {
        auto c = print.first_layer_wipe_tower_corners();
        if (!c.empty()) { auto b = unscaled(BoundingBox(c[0], c[2])); d.name = "wipe_tower"; d.id = 1000; add(BoundingBoxf(b.min, b.max)); }
    }
    out.bbox_all = {all.min.x(), all.min.y(), all.max.x(), all.max.y()};
    return out;
}

void slice(const bp_project &in, bp_progress progress, void *context, bp_sliced *sliced, std::string &warnings) {
    Job job; prepare(in, job, warnings);
    const size_t n = job.colors.size();
    Print print; GCodeProcessorResult result;
    if (job.extruders > 1) {
        // Like Bambu Studio's command line without a printer at hand: one AMS with four rolls on each nozzle.
        job.full.option<ConfigOptionStrings>("extruder_ams_count", true)->values.assign(job.extruders, "1#0|4#1");
        const auto *types = job.full.option<ConfigOptionStrings>("filament_type");
        std::vector<std::vector<DynamicPrintConfig>> rolls(job.extruders);
        size_t next = 0;
        for (auto &loaded : rolls) for (int i = 0; i < 4; ++i, ++next) {
            DynamicPrintConfig roll;
            roll.set_key_value("filament_colour", new ConfigOptionStrings({job.colors[next % n]}));
            roll.set_key_value("filament_type", new ConfigOptionStrings({types ? types->get_at(next % n) : std::string("PLA")}));
            roll.set_key_value("filament_is_support", new ConfigOptionBools({false}));
            roll.set_key_value("tray_name", new ConfigOptionStrings({"A1"}));
            loaded.push_back(std::move(roll));
        }
        print.set_extruder_filament_info(rolls);
    } else if (!job.groups) {
        job.full.option<ConfigOptionInts>("filament_map", true)->values.assign(n, 1);
        job.full.option<ConfigOptionInts>("filament_volume_map", true)->values.assign(n, job.full.option<ConfigOptionEnumsGeneric>("nozzle_volume_type", true)->values.at(0));
    }

    print.set_BBL_Printer(true); print.set_plate_index(0); print.set_plate_origin(Vec3d::Zero());
    print.apply(job.model, job.full);
    std::vector<StringObjectException> notes;
    auto wrong = print.validate(&notes);
    if (!wrong.string.empty()) throw Fail{BP_CANNOT_PRINT, wrong.string};
    if (print.empty()) throw Fail{BP_CANNOT_PRINT, "nothing to print"};
    Model::setExtruderParams(job.full, (int) n);
    Model::setPrintSpeedTable(job.full, print.config());
    std::atomic<int> shown{0}; std::atomic<bool> hanging{false};
    print.set_status_callback([&](const PrintBase::SlicingStatus &s) {
        if (s.message_type == PrintStateBase::SlicingNeedSupportOn) hanging = true;
        if (s.percent > shown) shown = s.percent;
        if (progress && progress(std::min<int>(shown, 99), context)) print.cancel();
    });
    const std::string gcode = (boost::filesystem::path(in.work_dir) / "plate_1.gcode").string();
    struct Remove { const std::string &path; ~Remove() { boost::system::error_code ec; boost::filesystem::remove(path, ec); } } remove{gcode};
    print.process();
    if (print.tool_ordering().all_extruders().size() > 1 && print.wipe_tower_data().tool_changes.empty()) throw Fail{BP_CANNOT_PRINT, "the purge tower for the color changes is missing"};
    std::string crash = print.get_conflict_string();
    if (!crash.empty()) throw Fail{BP_CANNOT_PRINT, "parts of the print run into each other"};
    result.filename = print.export_gcode(gcode, &result, nullptr);
    if (result.toolpath_outside || result.gcode_check_result.error_code) throw Fail{BP_CANNOT_PRINT, "the print doesn't stay on the plate"};

    ThumbnailData t[4];
    draw(job, in, View::Lit, t[0]); draw(job, in, View::Flat, t[1]); draw(job, in, View::Top, t[2]); draw(job, in, View::Pick, t[3]);
    PlateBBoxData box = first_layer(print, result);
    // As PartPlateList::store_to_3mf_structure.
    Plates plates; PlateData &pd = plates.one(); describe(pd, job);
    if (job.groups) { // as BackgroundSlicingProcess: what the engine decided belongs to the plate
        pd.filament_maps = print.get_filament_maps();
        pd.config.set_key_value("filament_map_mode", new ConfigOptionEnum<FilamentMapMode>(fmmAutoForFlush));
        pd.config.set_key_value("filament_map", new ConfigOptionInts(pd.filament_maps));
        pd.config.set_key_value("filament_volume_map", new ConfigOptionInts(print.get_filament_volume_maps()));
    }
    const auto seconds = (int) result.print_statistics.modes[size_t(PrintEstimatedStatistics::ETimeMode::Normal)].time;
    const double grams = print.print_statistics().total_weight;
    char weight[32]; std::snprintf(weight, sizeof weight, "%.2f", grams);
    pd.gcode_file = result.filename; pd.is_sliced_valid = true;
    pd.gcode_prediction = std::to_string(seconds); pd.gcode_weight = weight;
    pd.first_layer_time = std::to_string(box.first_layer_time);
    pd.toolpath_outside = result.toolpath_outside; pd.timelapse_warning_code = result.timelapse_warning_code;
    pd.is_label_object_enabled = result.label_object_enabled;
    pd.limit_filament_maps = result.limit_filament_maps; pd.layer_filaments = result.layer_filaments;
    pd.filament_change_sequence = result.filament_change_sequence; pd.nozzle_change_sequence = result.nozzle_change_sequence;
    pd.optimal_assignment = result.optimal_assignment; pd.pause_printing = result.pause_printing;
    pd.is_support_used = print.is_support_used(); pd.support_material_on_wipe_tower = print.support_material_on_wipe_tower();
    pd.warnings = result.warnings; pd.pattern_bbox_file = "valid_pattern_bbox";
    pd.parse_filament_info(&result);
    const auto *ids = job.cfg.option<ConfigOptionStrings>("filament_ids");
    for (auto &f : pd.slice_filaments_info) { // Bambu Handy matches these with the rolls in the AMS
        std::string shown;
        f.type = job.cfg.get_filament_type(shown, f.id); f.color = job.colors.at(f.id); f.filament_id = ids ? ids->get_at(f.id) : "";
        box.filament_ids.push_back(f.id); box.filament_colors.push_back(f.color);
    }
    if (sliced) { sliced->seconds = seconds; sliced->grams = grams; sliced->layers = (int) print.objects().front()->layer_count(); sliced->needs_supports = hanging && !in.supports; }
    print.clear(); result.moves.clear(); result.moves.shrink_to_fit(); // the largest things in memory

    StoreParams p;
    add_pictures(t, pd, p);
    p.id_bboxes = {&box};
    p.path = in.output_path; p.model = &job.model; p.plate_data_list = plates.list; p.config = &job.cfg; p.export_plate_idx = 0;
    p.project_presets = g_bundle->get_current_project_embedded_presets();
    p.strategy = SaveStrategy::Silence | SaveStrategy::SkipModel | SaveStrategy::WithGcode | SaveStrategy::SkipAuxiliary; // as for sending
    if (!store_bbs_3mf(p)) throw Fail{BP_SAVE_FAILED, "the engine could not write the sliced file"};
    if (progress) progress(100, context);
}

template<class F> int run(const bp_project *in, char *error, size_t error_size, char *warnings, size_t warnings_size, F work) {
    int code = BP_OK; std::string text, notes;
    try { if (!in) throw Fail{BP_BAD_INPUT, "missing input"}; work(notes); }
    catch (const Fail &f) { code = f.code; text = f.text; }
    catch (const CanceledException &) { code = BP_CANCELLED; text = "stopped"; }
    catch (const SlicingError &e) { code = BP_CANNOT_PRINT; text = e.what(); }
    catch (const SlicingErrors &e) { code = BP_CANNOT_PRINT; text = e.errors_.empty() ? e.what() : e.errors_[0].what(); }
    catch (const std::exception &e) { code = BP_ENGINE_ERROR; text = e.what(); }
    catch (...) { code = BP_ENGINE_ERROR; text = "unknown error"; }
    if (error && error_size) std::snprintf(error, error_size, "%s", text.c_str());
    if (warnings && warnings_size) std::snprintf(warnings, warnings_size, "%s", notes.c_str());
    return code;
}
}

extern "C" int bp_save_project(const bp_project *in, char *error, size_t error_size, char *warnings, size_t warnings_size) {
    return run(in, error, error_size, warnings, warnings_size, [&](std::string &notes) { save(*in, notes); });
}

extern "C" int bp_slice_project(const bp_project *in, bp_progress progress, void *context, bp_sliced *sliced, char *error, size_t error_size, char *warnings, size_t warnings_size) {
    return run(in, error, error_size, warnings, warnings_size, [&](std::string &notes) { slice(*in, progress, context, sliced, notes); });
}
