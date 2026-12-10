#include "SDL3/SDL.h"
#include "SDL3/SDL_video.h"
#include "SDL3/SDL_events.h"
#include "SDL3/SDL_gpu.h"
//no vulkan-1.lib is linked: every Vulkan call goes through a function pointer the driver hands out
//(Renderer/backends/vulkan/Vk.zig), so the headers only bring the types and the PFN_vk* pointer types
#define VK_NO_PROTOTYPES
#include "vulkan/vulkan.h"
#include "SDL3/SDL_vulkan.h"
