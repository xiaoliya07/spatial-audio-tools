#include "iclforge/objects/oamd.hpp"
#include <algorithm>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <vector>

int main(int argc, char** argv) try {
    if (argc != 3) return 2;
    using namespace iclforge::objects::oba;
    Program program;
    std::ifstream scene(argv[1]);
    std::ofstream packets(argv[2], std::ios::binary);
    unsigned bed_mask;
    if (!(scene >> bed_mask >> program.dynamic_objects) ||
        bed_mask > 1023 || program.dynamic_objects < 1 || program.dynamic_objects > 32 ||
        bed::channel_count(bed_mask) + program.dynamic_objects > 32 || !packets) return 2;
    program.bed = static_cast<uint16_t>(bed_mask);
    program.dynamic_only = bed_mask == 0;
    program.lfe = false;
    std::vector<DynamicObject> objects(program.dynamic_objects);
    uint32_t sample;
    while (scene >> sample) {
        int ramp_samples = 0;
        for (auto& object : objects) {
            int ramp, elevation;
            double width, depth, height;
            if (!(scene >> object.position.x >> object.position.y >> object.position.z >> ramp >> elevation >> width >> depth >> height)) return 2;
            object.enable_elevation = elevation;
            object.size = {width, depth, height};
            ramp_samples = std::max(ramp_samples, ramp);
        }
        auto data = build_payload(program, objects, ramp_samples);
        if (data.empty()) return 2;
        uint32_t header[] = {sample, static_cast<uint32_t>(data.size())};
        packets.write(reinterpret_cast<const char*>(header), sizeof header);
        packets.write(reinterpret_cast<const char*>(data.data()), data.size());
    }
    packets.close();
    return scene.eof() && packets.good() ? 0 : 1;
}
catch (const std::exception& error) {
    std::cerr << "ajoctest OAMD: " << error.what() << "\n";
    return 1;
}
