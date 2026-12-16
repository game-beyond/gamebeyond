// SPIR-V to MSL the way MoltenVK 1.2.10 converts a fragment shader on Apple
// silicon: Metal 3, argument buffers, padded resources, set 0 binding 0
// mapped to texture 0 and sampler 1.
#include "spirv_msl.hpp"
#include <fstream>
#include <iostream>
#include <iterator>

int main(int argc, char **argv)
{
	if (argc != 2) { std::cerr << "usage: to-msl FILE.spv\n"; return 2; }
	std::ifstream file(argv[1], std::ios::binary);
	std::vector<char> bytes((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
	std::vector<uint32_t> words(bytes.size() / 4);
	memcpy(words.data(), bytes.data(), words.size() * 4);

	spirv_cross::CompilerMSL compiler(std::move(words));
	auto options = compiler.get_msl_options();
	options.set_msl_version(3, 0);
	options.argument_buffers = true;
	options.argument_buffers_tier = spirv_cross::CompilerMSL::Options::ArgumentBuffersTier::Tier2;
	options.pad_argument_buffer_resources = true;
	compiler.set_msl_options(options);

	spirv_cross::MSLResourceBinding binding;
	binding.stage = spv::ExecutionModelFragment;
	binding.desc_set = 0;
	binding.binding = 0;
	binding.msl_texture = 0;
	binding.msl_sampler = 1;
	binding.basetype = spirv_cross::SPIRType::SampledImage;
	binding.count = 1;
	compiler.add_msl_resource_binding(binding);
	std::cout << compiler.compile();
	return 0;
}
