#include "TangoParityRandom.h"

#include <mutex>
#include <random>

namespace {
std::mutex generatorMutex;
std::mt19937 generator;
} // namespace

extern "C" void tango_parity_random_seed(uint32_t seed) {
  std::lock_guard<std::mutex> lock(generatorMutex);
  generator.seed(seed);
}

extern "C" double tango_parity_random_unit(void) {
  std::lock_guard<std::mutex> lock(generatorMutex);
  return std::uniform_real_distribution<double>()(generator);
}
