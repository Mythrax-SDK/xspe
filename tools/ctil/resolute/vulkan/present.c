/* present.c - the vulkan resolute's device layer: device, frames, targets, presentation.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * What the presenter (src/present) cannot say in Vulkan commands alone:
 * the instance and the device, the images the RSX surfaces become, a
 * host-visible upload buffer, the frame's command buffer and its
 * submission, and showing an image: blitted to the SDL3 window's swapchain
 * (built with CTIL_HAVE_SDL3, tools/ctil/resolute/sdl3), or to an
 * offscreen image that is read back (headless), whose pixels the
 * description can read and dump as a PPM.
 *
 * Layouts: colour targets stay in COLOR_ATTACHMENT_OPTIMAL, depth targets
 * in DEPTH_ATTACHMENT_OPTIMAL or DEPTH_STENCIL_ATTACHMENT_OPTIMAL, between
 * and within frames; a frame ends with the shown image blitted out and put
 * back. One frame is in flight: frame_begin waits for the last one.
 *
 * Textures (src/present/texture.lisp): sampled images with levels and
 * layers (cube faces, 3D slices) filled from the upload buffer, and a
 * write-back buffer that images are copied into for the description to
 * store in guest memory. Every image's layout is tracked; host_vkp_image_use
 * moves it to what it is used as next (attachment, sampled, transfer).
 * The pipeline layout's set 0 is the texture set: 20 combined image
 * samplers, pushed per draw (VK_KHR_push_descriptor).
 *
 * Environment: KIT_VK_DEVICE=<n> (CTIL_ENV) picks a physical device (default: the
 * first discrete GPU); KIT_PRESENT_DUMP=<dir> writes every headless frame
 * as <dir>/frame-NNNNN.ppm.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <vulkan/vulkan.h>

#include "vulkan.h"
#include "vklimits.h"       /* this build's Vulkan limits, features, extensions (<build>/gen) */

#ifdef CTIL_HAVE_SDL3
#include "sdl3.h"
#endif

extern VkDevice CTIL_N(vk_device);    /* vulkan.c: extension commands are looked up through it */

#define MAX_IMAGES 2048
#define UPLOAD_SIZE (64u << 20)
#define WRITEBACK_SIZE (16u << 20)
#define TEXTURE_BINDINGS 20

struct target {
	VkImage image;
	VkImageView view;
	VkDeviceMemory mem;
	uint32_t width, height, format, depth;
	VkImageLayout layout;
	uint32_t extent, layers, levels, flags;  /* textures: depth (3D), layers, levels, host_vkp_texture flags */
};

static struct {
	int open, window;
	VkInstance inst;
	VkPhysicalDevice pd;
	VkDevice dev;
	VkQueue queue;
	uint32_t family;
	VkCommandPool pool;
	VkCommandBuffer cb;
	VkFence fence;
	int recording, submitted;
	uint32_t width, height, frames;
	/* window */
	VkSurfaceKHR surface;
	VkSwapchainKHR swapchain;
	VkImage sc_images[8];
	uint32_t sc_count;
	VkExtent2D sc_extent;
	VkSemaphore acquired, rendered;
	/* headless: the shown image and its read-back copy */
	struct target out;
	VkBuffer read_buf;
	VkDeviceMemory read_mem;
	uint8_t *read_ptr;
	/* render targets, the upload buffer, the empty pipeline layout */
	struct target img[MAX_IMAGES];
	uint32_t nimg;
	/* textures: the write-back buffer, the texture set layout */
	VkBuffer wb_buf;
	VkDeviceMemory wb_mem;
	uint8_t *wb_ptr;
	VkDescriptorSetLayout tex_layout;
	int push_descriptor, custom_border;
	VkBuffer up_buf;
	VkDeviceMemory up_mem;
	uint8_t *up_ptr;
	VkPipelineLayout layout;
	/* translated programs: set 1 = the constant banks (dynamic offsets into
	   the upload buffer); set 0 is empty without push descriptors */
	VkDescriptorSetLayout prog_layout, empty_layout;
	VkDescriptorPool dpool;
	VkDescriptorSet prog_set;
	/* the rasterizers' memory (host_vkp_raster_*): an R16_UINT storage image, the compute
	   pipelines' layout and set (0 the memory, 1 the parameters, 2 the output picture) */
	struct target raster;
	uint32_t raster_out;              /* the output picture: an image number, 0 none */
	VkDescriptorSetLayout raster_set_layout;
	VkPipelineLayout raster_layout;
	VkDescriptorPool raster_pool;
	VkDescriptorSet raster_set;
} P;

static void fail(const char *what, VkResult r)
{
	fprintf(stderr, "present: %s failed (%d)\n", what, (int)r);
}

static int32_t memory_type(uint32_t bits, VkMemoryPropertyFlags want)
{
	VkPhysicalDeviceMemoryProperties mp;
	uint32_t i;
	vkGetPhysicalDeviceMemoryProperties(P.pd, &mp);
	for (i = 0; i < mp.memoryTypeCount; i++)
		if ((bits & (1u << i)) && (mp.memoryTypes[i].propertyFlags & want) == want)
			return (int32_t)i;
	return -1;
}

static int alloc_bind(VkMemoryRequirements *req, VkMemoryPropertyFlags want, VkDeviceMemory *mem)
{
	VkMemoryAllocateInfo ai;
	int32_t t = memory_type(req->memoryTypeBits, want);
	VkResult r;
	if (t < 0)
		return -1;
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
	ai.allocationSize = req->size;
	ai.memoryTypeIndex = (uint32_t)t;
	r = vkAllocateMemory(P.dev, &ai, NULL, mem);
	if (r != VK_SUCCESS) {
		fail("vkAllocateMemory", r);
		return -1;
	}
	return 0;
}

static int make_buffer(VkDeviceSize size, VkBufferUsageFlags usage, VkBuffer *buf, VkDeviceMemory *mem,
	uint8_t **ptr)
{
	VkBufferCreateInfo bi;
	VkMemoryRequirements req;
	void *p;
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
	bi.size = size;
	bi.usage = usage;
	if (vkCreateBuffer(P.dev, &bi, NULL, buf) != VK_SUCCESS)
		return -1;
	vkGetBufferMemoryRequirements(P.dev, *buf, &req);
	/* what the host reads back is best cached (uncached reads are slow) */
	if (!((usage & VK_BUFFER_USAGE_TRANSFER_DST_BIT) &&
		    alloc_bind(&req, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT |
			    VK_MEMORY_PROPERTY_HOST_CACHED_BIT, mem) == 0) &&
	    alloc_bind(&req, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, mem))
		return -1;
	vkBindBufferMemory(P.dev, *buf, *mem, 0);
	if (vkMapMemory(P.dev, *mem, 0, size, 0, &p) != VK_SUCCESS)
		return -1;
	*ptr = p;
	return 0;
}

static int is_depth(uint32_t format)
{
	return format == VK_FORMAT_D16_UNORM || format == VK_FORMAT_D24_UNORM_S8_UINT ||
		format == VK_FORMAT_D32_SFLOAT || format == VK_FORMAT_D32_SFLOAT_S8_UINT ||
		format == VK_FORMAT_X8_D24_UNORM_PACK32;
}

static int has_stencil(uint32_t format)
{
	return format == VK_FORMAT_D24_UNORM_S8_UINT || format == VK_FORMAT_D32_SFLOAT_S8_UINT;
}

static VkImageAspectFlags aspects(uint32_t format)
{
	if (!is_depth(format))
		return VK_IMAGE_ASPECT_COLOR_BIT;
	return VK_IMAGE_ASPECT_DEPTH_BIT | (has_stencil(format) ? VK_IMAGE_ASPECT_STENCIL_BIT : 0);
}

static void barrier(VkCommandBuffer cb, VkImage image, uint32_t format, VkImageLayout from, VkImageLayout to)
{
	VkImageMemoryBarrier b;
	memset(&b, 0, sizeof b);
	b.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER;
	b.srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT;
	b.dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT;
	b.oldLayout = from;
	b.newLayout = to;
	b.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
	b.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
	b.image = image;
	b.subresourceRange.aspectMask = aspects(format);
	b.subresourceRange.levelCount = VK_REMAINING_MIP_LEVELS;
	b.subresourceRange.layerCount = VK_REMAINING_ARRAY_LAYERS;
	vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0,
		NULL, 0, NULL, 1, &b);
}

static int make_image(struct target *t, uint32_t width, uint32_t height, uint32_t format, VkImageUsageFlags usage)
{
	VkImageCreateInfo ii;
	VkImageViewCreateInfo vi;
	VkMemoryRequirements req;
	VkResult r;
	memset(t, 0, sizeof *t);
	memset(&ii, 0, sizeof ii);
	ii.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO;
	ii.imageType = VK_IMAGE_TYPE_2D;
	ii.format = (VkFormat)format;
	ii.extent.width = width;
	ii.extent.height = height;
	ii.extent.depth = 1;
	ii.mipLevels = 1;
	ii.arrayLayers = 1;
	ii.samples = VK_SAMPLE_COUNT_1_BIT;
	ii.tiling = VK_IMAGE_TILING_OPTIMAL;
	ii.usage = usage;
	ii.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
	r = vkCreateImage(P.dev, &ii, NULL, &t->image);
	if (r != VK_SUCCESS) {
		fail("vkCreateImage", r);
		return -1;
	}
	vkGetImageMemoryRequirements(P.dev, t->image, &req);
	if (alloc_bind(&req, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &t->mem))
		return -1;
	vkBindImageMemory(P.dev, t->image, t->mem, 0);
	t->width = width;
	t->height = height;
	t->format = format;
	t->depth = (uint32_t)is_depth(format);
	t->layout = VK_IMAGE_LAYOUT_UNDEFINED;
	if (!(usage & (VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT)))
		return 0;       /* a transfer image: no view */
	memset(&vi, 0, sizeof vi);
	vi.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO;
	vi.image = t->image;
	vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
	vi.format = (VkFormat)format;
	vi.subresourceRange.aspectMask = aspects(format);
	vi.subresourceRange.levelCount = 1;
	vi.subresourceRange.layerCount = 1;
	r = vkCreateImageView(P.dev, &vi, NULL, &t->view);
	if (r != VK_SUCCESS) {
		fail("vkCreateImageView", r);
		return -1;
	}
	return 0;
}

static void destroy_image(struct target *t)
{
	if (t->view)
		vkDestroyImageView(P.dev, t->view, NULL);
	if (t->image)
		vkDestroyImage(P.dev, t->image, NULL);
	if (t->mem)
		vkFreeMemory(P.dev, t->mem, NULL);
	memset(t, 0, sizeof *t);
}

/* run one command buffer to completion (set-up work outside frames) */
static VkCommandBuffer one_shot_begin(void)
{
	VkCommandBufferAllocateInfo ai;
	VkCommandBufferBeginInfo bi;
	VkCommandBuffer cb;
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
	ai.commandPool = P.pool;
	ai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
	ai.commandBufferCount = 1;
	if (vkAllocateCommandBuffers(P.dev, &ai, &cb) != VK_SUCCESS)
		return VK_NULL_HANDLE;
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
	bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
	vkBeginCommandBuffer(cb, &bi);
	return cb;
}

static void one_shot_end(VkCommandBuffer cb)
{
	VkSubmitInfo si;
	vkEndCommandBuffer(cb);
	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	si.commandBufferCount = 1;
	si.pCommandBuffers = &cb;
	vkQueueSubmit(P.queue, 1, &si, VK_NULL_HANDLE);
	vkQueueWaitIdle(P.queue);
	vkFreeCommandBuffers(P.dev, P.pool, 1, &cb);
}

static VkImageLayout attachment_layout(uint32_t format)
{
	if (!is_depth(format))
		return VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
	return has_stencil(format) ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL
				   : VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL;
}

/* ---- the instance and the device -------------------------------------------------------- */

static int has_extension(VkExtensionProperties *ext, uint32_t n, const char *name)
{
	uint32_t i;
	for (i = 0; i < n; i++)
		if (!strcmp(ext[i].extensionName, name))
			return 1;
	return 0;
}

#ifndef CTIL_VK_GPU
#define CTIL_VK_GPU (-1) /* no build-time GPU: the first discrete one */
#endif

static int pick_device(void)
{
	VkPhysicalDevice pds[16];
	uint32_t n = 16, i, pick = 0;
	const char *env = getenv(CTIL_ENV("VK_DEVICE"));
	if (vkEnumeratePhysicalDevices(P.inst, &n, pds) < 0 || n == 0)
		return -1;
	if (env) {
		pick = (uint32_t)atoi(env);
		if (pick >= n)
			pick = 0;
	} else if (CTIL_VK_GPU >= 0 && (uint32_t)CTIL_VK_GPU < n) {
		/* a device build: the GPU its limits were taken from (XSPE_VK_GPU) */
		pick = (uint32_t)CTIL_VK_GPU;
	} else {
		for (i = 0; i < n; i++) {
			VkPhysicalDeviceProperties pp;
			vkGetPhysicalDeviceProperties(pds[i], &pp);
			if (pp.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU) {
				pick = i;
				break;
			}
		}
	}
	P.pd = pds[pick];
	return 0;
}

static int make_device(void)
{
	VkQueueFamilyProperties qf[16];
	uint32_t nq = 16, i, next = 0;
	VkExtensionProperties ext[512];
	uint32_t next_n = 512;
	const char *names[12];
	float prio = 1.0f;
	VkDeviceQueueCreateInfo qi;
	VkDeviceCreateInfo di;
	VkPhysicalDeviceVulkan12Features f12;
	VkPhysicalDeviceVulkan13Features f13;
	VkPhysicalDeviceDepthClipEnableFeaturesEXT clip;
	VkPhysicalDeviceColorWriteEnableFeaturesEXT cw;
	VkPhysicalDeviceCustomBorderColorFeaturesEXT cb;
	VkPhysicalDeviceFeatures2 f2;
	VkResult r;

	vkGetPhysicalDeviceQueueFamilyProperties(P.pd, &nq, qf);
	P.family = nq;
	for (i = 0; i < nq; i++) {
		VkBool32 ok = VK_TRUE;
		if (P.surface)
			vkGetPhysicalDeviceSurfaceSupportKHR(P.pd, i, P.surface, &ok);
		if ((qf[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) && ok) {
			P.family = i;
			break;
		}
	}
	if (P.family == nq)
		return -1;
	vkEnumerateDeviceExtensionProperties(P.pd, NULL, &next_n, ext);
	/* the pipeline create info of src/isa/vk/emit.lisp chains these */
	if (has_extension(ext, next_n, "VK_EXT_depth_clip_enable"))
		names[next++] = "VK_EXT_depth_clip_enable";
	if (has_extension(ext, next_n, "VK_EXT_provoking_vertex"))
		names[next++] = "VK_EXT_provoking_vertex";
	if (has_extension(ext, next_n, "VK_EXT_color_write_enable"))
		names[next++] = "VK_EXT_color_write_enable";
	if (has_extension(ext, next_n, "VK_KHR_line_rasterization"))
		names[next++] = "VK_KHR_line_rasterization";
	else if (has_extension(ext, next_n, "VK_EXT_line_rasterization"))
		names[next++] = "VK_EXT_line_rasterization";
	if (P.window)
		names[next++] = "VK_KHR_swapchain";
	/* textures: pushed descriptors, custom border colours (build-time: vklimits.h) */
#ifdef KIT_VK_EXTENSION_KHR_PUSH_DESCRIPTOR
	P.push_descriptor = 1;
	names[next++] = "VK_KHR_push_descriptor";
#endif
#if defined(KIT_VK_EXTENSION_EXT_CUSTOM_BORDER_COLOR) && KIT_VK_FEATURE_CUSTOM_BORDER_COLORS && \
	KIT_VK_FEATURE_CUSTOM_BORDER_COLOR_WITHOUT_FORMAT
	P.custom_border = 1;
	names[next++] = "VK_EXT_custom_border_color";
#endif

	memset(&qi, 0, sizeof qi);
	qi.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
	qi.queueFamilyIndex = P.family;
	qi.queueCount = 1;
	qi.pQueuePriorities = &prio;
	memset(&cw, 0, sizeof cw);
	cw.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COLOR_WRITE_ENABLE_FEATURES_EXT;
	cw.colorWriteEnable = VK_TRUE;
	memset(&clip, 0, sizeof clip);
	clip.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT;
	clip.pNext = &cw;
	clip.depthClipEnable = VK_TRUE;
	memset(&f13, 0, sizeof f13);
	f13.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES;
	f13.pNext = &clip;
	f13.dynamicRendering = VK_TRUE;
	memset(&f12, 0, sizeof f12);
	f12.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES;
	f12.pNext = &f13;
	f12.separateDepthStencilLayouts = VK_TRUE;
	memset(&f2, 0, sizeof f2);
	f2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
	f2.pNext = &f12;
	f2.features.fillModeNonSolid = VK_TRUE;
	f2.features.wideLines = VK_TRUE;
	f2.features.depthClamp = VK_TRUE;
	f2.features.depthBounds = VK_TRUE;
	f2.features.logicOp = VK_TRUE;
	f2.features.samplerAnisotropy = KIT_VK_FEATURE_SAMPLER_ANISOTROPY;
	f2.features.textureCompressionBC = KIT_VK_FEATURE_TEXTURE_COMPRESSION_BC;
	f12.samplerMirrorClampToEdge = KIT_VK_FEATURE_SAMPLER_MIRROR_CLAMP_TO_EDGE;
	f2.features.shaderClipDistance = KIT_VK_FEATURE_SHADER_CLIP_DISTANCE; /* translated vertex programs */
	if (!has_extension(ext, next_n, "VK_EXT_depth_clip_enable"))
		f13.pNext = has_extension(ext, next_n, "VK_EXT_color_write_enable") ? (void *)&cw : NULL;
	else if (!has_extension(ext, next_n, "VK_EXT_color_write_enable"))
		clip.pNext = NULL;
	memset(&di, 0, sizeof di);
	di.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
	di.pNext = &f2;
	if (P.custom_border) {
		memset(&cb, 0, sizeof cb);
		cb.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CUSTOM_BORDER_COLOR_FEATURES_EXT;
		cb.customBorderColors = VK_TRUE;
		cb.customBorderColorWithoutFormat = VK_TRUE;
		cb.pNext = f2.pNext;
		f2.pNext = &cb;
	}
	di.queueCreateInfoCount = 1;
	di.pQueueCreateInfos = &qi;
	di.enabledExtensionCount = next;
	di.ppEnabledExtensionNames = names;
	r = vkCreateDevice(P.pd, &di, NULL, &P.dev);
	if (r != VK_SUCCESS) {
		fail("vkCreateDevice", r);
		return -1;
	}
	vkGetDeviceQueue(P.dev, P.family, 0, &P.queue);
	CTIL_N(vk_device) = P.dev;
	return 0;
}

#ifdef CTIL_HAVE_SDL3
static int make_swapchain(void)
{
	VkSurfaceCapabilitiesKHR caps;
	VkSurfaceFormatKHR formats[32];
	uint32_t nf = 32, i;
	VkSwapchainCreateInfoKHR si;
	VkSemaphoreCreateInfo sem;
	VkResult r;
	vkGetPhysicalDeviceSurfaceCapabilitiesKHR(P.pd, P.surface, &caps);
	vkGetPhysicalDeviceSurfaceFormatsKHR(P.pd, P.surface, &nf, formats);
	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR;
	si.surface = P.surface;
	si.minImageCount = caps.minImageCount + 1;
	if (caps.maxImageCount && si.minImageCount > caps.maxImageCount)
		si.minImageCount = caps.maxImageCount;
	si.imageFormat = formats[0].format;
	si.imageColorSpace = formats[0].colorSpace;
	for (i = 0; i < nf; i++)
		if (formats[i].format == VK_FORMAT_B8G8R8A8_UNORM) {
			si.imageFormat = formats[i].format;
			si.imageColorSpace = formats[i].colorSpace;
		}
	si.imageExtent = caps.currentExtent;
	if (si.imageExtent.width == 0xFFFFFFFFu) {
		si.imageExtent.width = P.width;
		si.imageExtent.height = P.height;
	}
	si.imageArrayLayers = 1;
	si.imageUsage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
	si.imageSharingMode = VK_SHARING_MODE_EXCLUSIVE;
	si.preTransform = caps.currentTransform;
	si.compositeAlpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
	si.presentMode = VK_PRESENT_MODE_FIFO_KHR;
	si.clipped = VK_TRUE;
	r = vkCreateSwapchainKHR(P.dev, &si, NULL, &P.swapchain);
	if (r != VK_SUCCESS) {
		fail("vkCreateSwapchainKHR", r);
		return -1;
	}
	P.sc_extent = si.imageExtent;
	P.sc_count = 8;
	vkGetSwapchainImagesKHR(P.dev, P.swapchain, &P.sc_count, P.sc_images);
	memset(&sem, 0, sizeof sem);
	sem.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO;
	vkCreateSemaphore(P.dev, &sem, NULL, &P.acquired);
	vkCreateSemaphore(P.dev, &sem, NULL, &P.rendered);
	return 0;
}
#endif

/* set 0 of the pipeline layout: TEXTURE_BINDINGS combined image samplers, pushed */
static int make_texture_set_layout(void)
{
	VkDescriptorSetLayoutBinding b[TEXTURE_BINDINGS];
	VkDescriptorSetLayoutCreateInfo ci;
	uint32_t i;
	if (!P.push_descriptor)
		return -1;
	memset(b, 0, sizeof b);
	for (i = 0; i < TEXTURE_BINDINGS; i++) {
		b[i].binding = i;
		b[i].descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
		b[i].descriptorCount = 1;
		b[i].stageFlags = VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT;
	}
	memset(&ci, 0, sizeof ci);
	ci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
	ci.flags = VK_DESCRIPTOR_SET_LAYOUT_CREATE_PUSH_DESCRIPTOR_BIT_KHR;
	ci.bindingCount = TEXTURE_BINDINGS;
	ci.pBindings = b;
	return vkCreateDescriptorSetLayout(P.dev, &ci, NULL, &P.tex_layout) == VK_SUCCESS ? 0 : -1;
}

/* set 1 of the pipeline layout, for translated RSX programs
   (src/isel/rsxspvt.lisp): bindings 0 and 1 = the vertex and fragment
   constant banks, uniform buffers in the upload buffer at dynamic offsets
   (host_vkp_bind_programs) */
#define VP_BANK_BYTES (516 * 16)
#define FP_BANK_BYTES (256 * 16)
static int make_program_set(void)
{
	VkDescriptorSetLayoutBinding b[2];
	VkDescriptorSetLayoutCreateInfo dl;
	VkDescriptorPoolSize ps;
	VkDescriptorPoolCreateInfo pi;
	VkDescriptorSetAllocateInfo ai;
	VkDescriptorBufferInfo bi[2];
	VkWriteDescriptorSet w;
	uint32_t i;
	memset(b, 0, sizeof b);
	for (i = 0; i < 2; i++) {
		b[i].binding = i;
		b[i].descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC;
		b[i].descriptorCount = 1;
		b[i].stageFlags = VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT;
	}
	memset(&dl, 0, sizeof dl);
	dl.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
	dl.bindingCount = 2;
	dl.pBindings = b;
	if (vkCreateDescriptorSetLayout(P.dev, &dl, NULL, &P.prog_layout) != VK_SUCCESS)
		return -1;
	ps.type = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC;
	ps.descriptorCount = 2;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
	pi.maxSets = 1;
	pi.poolSizeCount = 1;
	pi.pPoolSizes = &ps;
	if (vkCreateDescriptorPool(P.dev, &pi, NULL, &P.dpool) != VK_SUCCESS)
		return -1;
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
	ai.descriptorPool = P.dpool;
	ai.descriptorSetCount = 1;
	ai.pSetLayouts = &P.prog_layout;
	if (vkAllocateDescriptorSets(P.dev, &ai, &P.prog_set) != VK_SUCCESS)
		return -1;
	bi[0].buffer = bi[1].buffer = P.up_buf;
	bi[0].offset = bi[1].offset = 0;
	bi[0].range = VP_BANK_BYTES;
	bi[1].range = FP_BANK_BYTES;
	memset(&w, 0, sizeof w);
	w.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
	w.dstSet = P.prog_set;
	w.descriptorCount = 2;
	w.descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC;
	w.pBufferInfo = bi;
	vkUpdateDescriptorSets(P.dev, 1, &w, 0, NULL);
	return 0;
}

uint32_t CTIL_N(host_vkp_shade_debug)(void)
{
	const char *v = getenv(CTIL_ENV("SHADE_DEBUG"));
	return v ? (uint32_t)strtoul(v, NULL, 10) : 0;
}

/* the constant banks of the draws that follow: offsets into the upload buffer
   (multiples of minUniformBufferOffsetAlignment) */
void CTIL_N(host_vkp_bind_programs)(uint32_t vp_offset, uint32_t fp_offset)
{
	uint32_t off[2];
	off[0] = vp_offset;
	off[1] = fp_offset;
	if (P.recording)
		vkCmdBindDescriptorSets(P.cb, VK_PIPELINE_BIND_POINT_GRAPHICS, P.layout, 1, 1, &P.prog_set, 2, off);
}

int32_t CTIL_N(host_vkp_open)(uint32_t width, uint32_t height, uint32_t mode)
{
	VkApplicationInfo app;
	VkInstanceCreateInfo ii;
	VkCommandPoolCreateInfo pi;
	VkCommandBufferAllocateInfo ai;
	VkFenceCreateInfo fi;
	VkPipelineLayoutCreateInfo li;
	const char *exts[8];
	uint32_t next = 0;
	VkResult r;

	if (P.open)
		return 0;
	memset(&P, 0, sizeof P);
	P.width = width;
	P.height = height;
#ifdef CTIL_HAVE_SDL3
	if (mode == 1 || (mode == 0 && CTIL_N(sdl3_available)())) {
		uint32_t n = 0, i;
		const char *const *se;
		if (CTIL_N(sdl3_open)(width, height))
			return -2;
		se = CTIL_N(sdl3_instance_extensions)(&n);
		for (i = 0; i < n && next < 8; i++)
			exts[next++] = se[i];
		P.window = 1;
	}
#else
	if (mode == 1) {
		fprintf(stderr, "present: no window (built without SDL3)\n");
		return -2;
	}
#endif
	memset(&app, 0, sizeof app);
	app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
	app.pApplicationName = CTIL_NAME;
	app.apiVersion = VK_API_VERSION_1_3;
	memset(&ii, 0, sizeof ii);
	ii.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
	ii.pApplicationInfo = &app;
	ii.enabledExtensionCount = next;
	ii.ppEnabledExtensionNames = exts;
	r = vkCreateInstance(&ii, NULL, &P.inst);
	if (r != VK_SUCCESS) {
		fail("vkCreateInstance", r);
		return -1;
	}
	if (pick_device())
		return -1;
#ifdef CTIL_HAVE_SDL3
	if (P.window && CTIL_N(sdl3_surface)(P.inst, &P.surface))
		return -2;
#endif
	if (make_device())
		return -1;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
	pi.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
	pi.queueFamilyIndex = P.family;
	vkCreateCommandPool(P.dev, &pi, NULL, &P.pool);
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
	ai.commandPool = P.pool;
	ai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
	ai.commandBufferCount = 1;
	vkAllocateCommandBuffers(P.dev, &ai, &P.cb);
	memset(&fi, 0, sizeof fi);
	fi.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
	vkCreateFence(P.dev, &fi, NULL, &P.fence);
	if (make_buffer(UPLOAD_SIZE, VK_BUFFER_USAGE_VERTEX_BUFFER_BIT | VK_BUFFER_USAGE_INDEX_BUFFER_BIT |
			    VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT |
			    VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
		    &P.up_buf, &P.up_mem, &P.up_ptr))
		return -1;
	{
		VkDescriptorSetLayout sets[2];
		memset(&li, 0, sizeof li);
		li.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
		if (make_texture_set_layout() == 0) {
			sets[0] = P.tex_layout;     /* set 0: textures (src/present/texture.lisp) */
		} else {
			VkDescriptorSetLayoutCreateInfo ci;
			memset(&ci, 0, sizeof ci);
			ci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
			vkCreateDescriptorSetLayout(P.dev, &ci, NULL, &P.empty_layout);
			sets[0] = P.empty_layout;
		}
		if (make_program_set())
			return -1;
		sets[1] = P.prog_layout;            /* set 1: the programs' constants (src/present/program.lisp) */
		li.setLayoutCount = 2;
		li.pSetLayouts = sets;
		vkCreatePipelineLayout(P.dev, &li, NULL, &P.layout);
	}
	if (make_buffer(WRITEBACK_SIZE, VK_BUFFER_USAGE_TRANSFER_DST_BIT, &P.wb_buf, &P.wb_mem, &P.wb_ptr))
		return -1;
#ifdef CTIL_HAVE_SDL3
	if (P.window) {
		if (make_swapchain())
			return -1;
	} else
#endif
	{
		VkCommandBuffer cb;
		if (make_image(&P.out, width, height, VK_FORMAT_R8G8B8A8_UNORM,
			    VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT))
			return -1;
		if (make_buffer((VkDeviceSize)width * height * 4, VK_BUFFER_USAGE_TRANSFER_DST_BIT, &P.read_buf,
			    &P.read_mem, &P.read_ptr))
			return -1;
		memset(P.read_ptr, 0, (size_t)width * height * 4);
		cb = one_shot_begin();
		barrier(cb, P.out.image, P.out.format, VK_IMAGE_LAYOUT_UNDEFINED,
			VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
		one_shot_end(cb);
		P.out.layout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
	}
	P.open = 1;
	return 0;
}

void CTIL_N(host_vkp_close)(void)
{
	uint32_t i;
	if (!P.open)
		return;
	vkDeviceWaitIdle(P.dev);
	for (i = 0; i < P.nimg; i++)
		destroy_image(&P.img[i]);
	destroy_image(&P.out);
	if (P.read_buf) {
		vkDestroyBuffer(P.dev, P.read_buf, NULL);
		vkFreeMemory(P.dev, P.read_mem, NULL);
	}
	vkDestroyBuffer(P.dev, P.up_buf, NULL);
	vkFreeMemory(P.dev, P.up_mem, NULL);
	vkDestroyBuffer(P.dev, P.wb_buf, NULL);
	vkFreeMemory(P.dev, P.wb_mem, NULL);
	destroy_image(&P.raster);
	if (P.raster_layout) {
		vkDestroyPipelineLayout(P.dev, P.raster_layout, NULL);
		vkDestroyDescriptorPool(P.dev, P.raster_pool, NULL);
		vkDestroyDescriptorSetLayout(P.dev, P.raster_set_layout, NULL);
	}
	vkDestroyPipelineLayout(P.dev, P.layout, NULL);
	vkDestroyDescriptorPool(P.dev, P.dpool, NULL);
	vkDestroyDescriptorSetLayout(P.dev, P.prog_layout, NULL);
	if (P.empty_layout)
		vkDestroyDescriptorSetLayout(P.dev, P.empty_layout, NULL);
	if (P.tex_layout)
		vkDestroyDescriptorSetLayout(P.dev, P.tex_layout, NULL);
	vkDestroyFence(P.dev, P.fence, NULL);
	vkDestroyCommandPool(P.dev, P.pool, NULL);
#ifdef CTIL_HAVE_SDL3
	if (P.window) {
		vkDestroySemaphore(P.dev, P.acquired, NULL);
		vkDestroySemaphore(P.dev, P.rendered, NULL);
		vkDestroySwapchainKHR(P.dev, P.swapchain, NULL);
	}
#endif
	vkDestroyDevice(P.dev, NULL);
	CTIL_N(vk_device) = VK_NULL_HANDLE;
#ifdef CTIL_HAVE_SDL3
	if (P.window) {
		vkDestroySurfaceKHR(P.inst, P.surface, NULL);
		CTIL_N(sdl3_close)();
	}
#endif
	vkDestroyInstance(P.inst, NULL);
	memset(&P, 0, sizeof P);
}

uint64_t CTIL_N(host_vkp_device)(void)
{
	return (uint64_t)(uintptr_t)P.dev;
}

uint64_t CTIL_N(host_vkp_pipeline_layout)(void)
{
	return (uint64_t)(uintptr_t)P.layout;
}

int32_t CTIL_N(host_vkp_poll)(void)
{
#ifdef CTIL_HAVE_SDL3
	if (P.window)
		return CTIL_N(sdl3_poll)();
#endif
	return 0;
}

/* ---- render targets ---------------------------------------------------------------------- */

/* the first free image slot (a freed texture's), or the next new one */
static uint32_t free_slot(void)
{
	uint32_t i;
	for (i = 0; i < P.nimg; i++)
		if (!P.img[i].image)
			return i;
	return P.nimg;
}

uint32_t CTIL_N(host_vkp_image)(uint32_t width, uint32_t height, uint32_t format)
{
	struct target *t;
	VkCommandBuffer cb;
	VkImageUsageFlags usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
	uint32_t slot = free_slot();
	if (!P.open || slot >= MAX_IMAGES || width == 0 || height == 0)
		return 0;
	usage |= VK_IMAGE_USAGE_SAMPLED_BIT;
	usage |= is_depth(format) ? VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT : VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
	t = &P.img[slot];
	if (make_image(t, width, height, format, usage)) {
		destroy_image(t);
		return 0;
	}
	if (P.recording) {
		barrier(P.cb, t->image, format, VK_IMAGE_LAYOUT_UNDEFINED, attachment_layout(format));
	} else {
		cb = one_shot_begin();
		barrier(cb, t->image, format, VK_IMAGE_LAYOUT_UNDEFINED, attachment_layout(format));
		one_shot_end(cb);
	}
	t->layout = attachment_layout(format);
	t->layers = t->levels = t->extent = 1;
	if (slot == P.nimg)
		P.nimg++;
	return slot + 1;
}

uint64_t CTIL_N(host_vkp_image_view)(uint32_t image)
{
	if (image == 0 || image > P.nimg)
		return 0;
	return (uint64_t)(uintptr_t)P.img[image - 1].view;
}

/* ---- the upload buffer -------------------------------------------------------------------- */

uint64_t CTIL_N(host_vkp_upload_buffer)(void)
{
	return (uint64_t)(uintptr_t)P.up_buf;
}

uint32_t CTIL_N(host_vkp_upload_size)(void)
{
	return UPLOAD_SIZE;
}

/* what the device can do with FORMAT (a VkFormat) in optimal tiling: bit 0
   depth/stencil attachment, 1 colour attachment, 2 sampled, 3 transfer
   source, 4 transfer destination; 0 when no device is open */
uint32_t CTIL_N(host_vkp_format_features)(uint32_t format)
{
	VkFormatProperties fp;
	VkFormatFeatureFlags f;
	if (!P.open)
		return 0;
	vkGetPhysicalDeviceFormatProperties(P.pd, (VkFormat)format, &fp);
	f = fp.optimalTilingFeatures;
	return ((f & VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT) ? 1u : 0u)
		| ((f & VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT) ? 2u : 0u)
		| ((f & VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT) ? 4u : 0u)
		| ((f & VK_FORMAT_FEATURE_TRANSFER_SRC_BIT) ? 8u : 0u)
		| ((f & VK_FORMAT_FEATURE_TRANSFER_DST_BIT) ? 16u : 0u);
}

/* a line on stderr: what depends on the device (the GPU tests compare stdout) */
void CTIL_N(host_vkp_say)(const char *s)
{
	fprintf(stderr, "%s\n", s);
}

/* which depth/stencil formats the device can attach, one line on stderr */
void CTIL_N(host_vkp_say_depth_formats)(void)
{
	static const struct { VkFormat f; const char *name; } d[] = {
		{ VK_FORMAT_D24_UNORM_S8_UINT, "D24_UNORM_S8_UINT" }, { VK_FORMAT_D32_SFLOAT_S8_UINT, "D32_SFLOAT_S8_UINT" },
		{ VK_FORMAT_X8_D24_UNORM_PACK32, "X8_D24_UNORM_PACK32" }, { VK_FORMAT_D32_SFLOAT, "D32_SFLOAT" },
		{ VK_FORMAT_D16_UNORM, "D16_UNORM" },
	};
	size_t i;
	fprintf(stderr, "present: depth/stencil formats the device has:");
	for (i = 0; i < sizeof d / sizeof d[0]; i++)
		fprintf(stderr, " %s %s", d[i].name, (CTIL_N(host_vkp_format_features)(d[i].f) & 1) ? "yes" : "no");
	fprintf(stderr, "\n");
}

void CTIL_N(host_vkp_put8)(uint32_t offset, uint32_t value)
{
	if (offset < UPLOAD_SIZE)
		P.up_ptr[offset] = (uint8_t)value;
}

void CTIL_N(host_vkp_put16)(uint32_t offset, uint32_t value)
{
	uint16_t v = (uint16_t)value;
	if (offset + 2 <= UPLOAD_SIZE)
		memcpy(P.up_ptr + offset, &v, 2);
}

void CTIL_N(host_vkp_put32)(uint32_t offset, uint32_t value)
{
	if (offset + 4 <= UPLOAD_SIZE)
		memcpy(P.up_ptr + offset, &value, 4);
}

/* ---- frames --------------------------------------------------------------------------------- */

uint64_t CTIL_N(host_vkp_frame_begin)(void)
{
	VkCommandBufferBeginInfo bi;
	VkMemoryBarrier mb;
	if (!P.open)
		return 0;
	if (P.recording)
		return (uint64_t)(uintptr_t)P.cb;
	if (P.submitted) {
		vkWaitForFences(P.dev, 1, &P.fence, VK_TRUE, UINT64_MAX);
		vkResetFences(P.dev, 1, &P.fence);
		P.submitted = 0;
	}
	vkResetCommandBuffer(P.cb, 0);
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
	bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
	vkBeginCommandBuffer(P.cb, &bi);
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	mb.srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT | VK_ACCESS_HOST_WRITE_BIT;
	mb.dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT;
	vkCmdPipelineBarrier(P.cb, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT | VK_PIPELINE_STAGE_HOST_BIT,
		VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 1, &mb, 0, NULL, 0, NULL);
	P.recording = 1;
	return (uint64_t)(uintptr_t)P.cb;
}

void CTIL_N(host_vkp_pass_barrier)(void)
{
	VkMemoryBarrier mb;
	if (!P.recording)
		return;
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	mb.srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT;
	mb.dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT;
	vkCmdPipelineBarrier(P.cb, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 1,
		&mb, 0, NULL, 0, NULL);
}

static void blit(VkCommandBuffer cb, struct target *src, VkImage dst, uint32_t dw, uint32_t dh)
{
	VkImageBlit b;
	memset(&b, 0, sizeof b);
	b.srcSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	b.srcSubresource.layerCount = 1;
	b.srcOffsets[1].x = (int32_t)src->width;
	b.srcOffsets[1].y = (int32_t)src->height;
	b.srcOffsets[1].z = 1;
	b.dstSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	b.dstSubresource.layerCount = 1;
	b.dstOffsets[1].x = (int32_t)dw;
	b.dstOffsets[1].y = (int32_t)dh;
	b.dstOffsets[1].z = 1;
	barrier(cb, src->image, src->format, src->layout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
	vkCmdBlitImage(cb, src->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, dst, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
		1, &b, VK_FILTER_LINEAR);
	barrier(cb, src->image, src->format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, src->layout);
}

static void clear_black(VkCommandBuffer cb, VkImage dst)
{
	VkClearColorValue black;
	VkImageSubresourceRange range;
	memset(&black, 0, sizeof black);
	black.float32[3] = 1.0f;
	memset(&range, 0, sizeof range);
	range.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	range.levelCount = 1;
	range.layerCount = 1;
	vkCmdClearColorImage(cb, dst, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &black, 1, &range);
}

static void dump_frame(void)
{
	const char *dir = getenv(CTIL_ENV("PRESENT_DUMP"));
	char path[1024];
	if (!dir || P.window)
		return;
	snprintf(path, sizeof path, "%s/frame-%05u.ppm", dir, P.frames);
	CTIL_N(host_vkp_dump)(path);
}

int32_t CTIL_N(host_vkp_frame_end)(uint32_t image)
{
	VkSubmitInfo si;
	struct target *src = (image && image <= P.nimg && !P.img[image - 1].depth) ? &P.img[image - 1] : NULL;
	VkResult r;
	if (!P.open)
		return -1;
	CTIL_N(host_vkp_frame_begin)();
	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	si.commandBufferCount = 1;
	si.pCommandBuffers = &P.cb;
#ifdef CTIL_HAVE_SDL3
	if (P.window) {
		uint32_t index;
		VkPipelineStageFlags wait = VK_PIPELINE_STAGE_TRANSFER_BIT;
		VkPresentInfoKHR pi;
		r = vkAcquireNextImageKHR(P.dev, P.swapchain, UINT64_MAX, P.acquired, VK_NULL_HANDLE, &index);
		if (r < 0) {
			vkEndCommandBuffer(P.cb);
			P.recording = 0;
			return -1;
		}
		barrier(P.cb, P.sc_images[index], VK_FORMAT_B8G8R8A8_UNORM, VK_IMAGE_LAYOUT_UNDEFINED,
			VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
		if (src)
			blit(P.cb, src, P.sc_images[index], P.sc_extent.width, P.sc_extent.height);
		else
			clear_black(P.cb, P.sc_images[index]);
		barrier(P.cb, P.sc_images[index], VK_FORMAT_B8G8R8A8_UNORM, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
			VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
		vkEndCommandBuffer(P.cb);
		si.waitSemaphoreCount = 1;
		si.pWaitSemaphores = &P.acquired;
		si.pWaitDstStageMask = &wait;
		si.signalSemaphoreCount = 1;
		si.pSignalSemaphores = &P.rendered;
		r = vkQueueSubmit(P.queue, 1, &si, P.fence);
		P.recording = 0;
		P.submitted = (r == VK_SUCCESS);
		memset(&pi, 0, sizeof pi);
		pi.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR;
		pi.waitSemaphoreCount = 1;
		pi.pWaitSemaphores = &P.rendered;
		pi.swapchainCount = 1;
		pi.pSwapchains = &P.swapchain;
		pi.pImageIndices = &index;
		vkQueuePresentKHR(P.queue, &pi);
		P.frames++;
		return r == VK_SUCCESS ? 0 : -1;
	}
#endif
	{
		VkBufferImageCopy c;
		if (src)
			blit(P.cb, src, P.out.image, P.width, P.height);
		else
			clear_black(P.cb, P.out.image);
		barrier(P.cb, P.out.image, P.out.format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
			VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
		memset(&c, 0, sizeof c);
		c.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
		c.imageSubresource.layerCount = 1;
		c.imageExtent.width = P.width;
		c.imageExtent.height = P.height;
		c.imageExtent.depth = 1;
		vkCmdCopyImageToBuffer(P.cb, P.out.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, P.read_buf, 1, &c);
		barrier(P.cb, P.out.image, P.out.format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
			VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
		vkEndCommandBuffer(P.cb);
		r = vkQueueSubmit(P.queue, 1, &si, P.fence);
		P.recording = 0;
		if (r != VK_SUCCESS) {
			fail("vkQueueSubmit", r);
			return -1;
		}
		/* headless: the frame is read back before anyone looks at it */
		vkWaitForFences(P.dev, 1, &P.fence, VK_TRUE, UINT64_MAX);
		vkResetFences(P.dev, 1, &P.fence);
		P.frames++;
		dump_frame();
		return 0;
	}
}

/* ---- the shown frame, headless ---------------------------------------------------------------- */

uint32_t CTIL_N(host_vkp_pixel)(uint32_t x, uint32_t y)
{
	const uint8_t *p;
	if (!P.read_ptr || x >= P.width || y >= P.height)
		return 0;
	p = P.read_ptr + ((size_t)y * P.width + x) * 4;
	return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

int32_t CTIL_N(host_vkp_dump)(const char *path)
{
	FILE *f;
	uint8_t *row;
	uint32_t x, y;
	if (!P.read_ptr)
		return -1;
	f = fopen(path, "wb");
	if (!f)
		return -1;
	row = malloc((size_t)P.width * 3);
	if (!row) {
		fclose(f);
		return -1;
	}
	fprintf(f, "P6\n%u %u\n255\n", P.width, P.height);
	for (y = 0; y < P.height; y++) {
		const uint8_t *p = P.read_ptr + (size_t)y * P.width * 4;
		for (x = 0; x < P.width; x++)
			memcpy(row + 3 * x, p + 4 * x, 3);
		fwrite(row, 3, P.width, f);
	}
	free(row);
	fclose(f);
	return 0;
}

/* ---- textures (src/present/texture.lisp) ------------------------------------------------------ */

extern uint8_t *CTIL_N(mem);    /* guest memory (the unix resolute) */

/* FLAGS: bit 0 cube (6 layers per cube), bit 1 3D, bit 2 a view may use another format of the
   same size (sRGB) -> the image number, 0 on failure. The image starts UNDEFINED. */
uint32_t CTIL_N(host_vkp_texture)(uint32_t width, uint32_t height, uint32_t depth, uint32_t layers,
	uint32_t levels, uint32_t format, uint32_t flags)
{
	VkImageCreateInfo ii;
	VkMemoryRequirements req;
	struct target *t;
	uint32_t slot = free_slot();
	if (!P.open || slot >= MAX_IMAGES || width == 0 || height == 0)
		return 0;
	t = &P.img[slot];
	memset(t, 0, sizeof *t);
	memset(&ii, 0, sizeof ii);
	ii.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO;
	ii.flags = ((flags & 1) ? VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT : 0) |
		   ((flags & 4) ? VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT : 0);
	ii.imageType = (flags & 2) ? VK_IMAGE_TYPE_3D : VK_IMAGE_TYPE_2D;
	ii.format = (VkFormat)format;
	ii.extent.width = width;
	ii.extent.height = height;
	ii.extent.depth = (flags & 2) ? depth : 1;
	ii.mipLevels = levels ? levels : 1;
	ii.arrayLayers = (flags & 2) ? 1 : (layers ? layers : 1);
	ii.samples = VK_SAMPLE_COUNT_1_BIT;
	ii.tiling = VK_IMAGE_TILING_OPTIMAL;
	ii.usage = VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
	ii.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
	if (vkCreateImage(P.dev, &ii, NULL, &t->image) != VK_SUCCESS) {
		memset(t, 0, sizeof *t);
		return 0;
	}
	vkGetImageMemoryRequirements(P.dev, t->image, &req);
	if (alloc_bind(&req, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &t->mem)) {
		destroy_image(t);
		return 0;
	}
	vkBindImageMemory(P.dev, t->image, t->mem, 0);
	t->width = width;
	t->height = height;
	t->format = format;
	t->depth = (uint32_t)is_depth(format);
	t->layout = VK_IMAGE_LAYOUT_UNDEFINED;
	t->extent = ii.extent.depth;
	t->layers = ii.arrayLayers;
	t->levels = ii.mipLevels;
	t->flags = flags | 8;   /* bit 3: a texture */
	if (slot == P.nimg)
		P.nimg++;
	return slot + 1;
}

/* forget IMAGE (a texture's; the frame being recorded may still use it: destroyed once it is done) */
void CTIL_N(host_vkp_image_free)(uint32_t image)
{
	if (image == 0 || image > P.nimg || !P.img[image - 1].image)
		return;
	if (P.recording || P.submitted)
		vkDeviceWaitIdle(P.dev);      /* TODO: a deferred-free list per frame */
	destroy_image(&P.img[image - 1]);
}

uint64_t CTIL_N(host_vkp_image_handle)(uint32_t image)
{
	if (image == 0 || image > P.nimg)
		return 0;
	return (uint64_t)(uintptr_t)P.img[image - 1].image;
}

/* move IMAGE to what it is used as next, in the frame's commands: 0 attachment, 1 sampled,
   2 transfer source, 3 transfer destination (outside a rendering) */
void CTIL_N(host_vkp_image_use)(uint32_t image, uint32_t use)
{
	struct target *t;
	VkImageLayout want;
	if (image == 0 || image > P.nimg || !P.img[image - 1].image)
		return;
	t = &P.img[image - 1];
	switch (use) {
	case 0: want = attachment_layout(t->format); break;
	case 1: want = t->depth ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL
				: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL; break;
	case 2: want = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL; break;
	default: want = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL; break;
	}
	if (want == t->layout)
		return;
	CTIL_N(host_vkp_frame_begin)();
	barrier(P.cb, t->image, t->format, t->layout, want);
	t->layout = want;
}

/* record a copy of the upload buffer at OFFSET (tightly packed rows) into LEVEL, LAYER (or the
   3D level's DEPTH slices) of IMAGE; the image is moved to transfer destination first */
void CTIL_N(host_vkp_texture_copy)(uint32_t image, uint32_t level, uint32_t layer, uint32_t width,
	uint32_t height, uint32_t depth, uint32_t offset)
{
	struct target *t;
	VkBufferImageCopy c;
	if (image == 0 || image > P.nimg || !P.img[image - 1].image)
		return;
	t = &P.img[image - 1];
	CTIL_N(host_vkp_image_use)(image, 3);
	memset(&c, 0, sizeof c);
	c.bufferOffset = offset;
	c.imageSubresource.aspectMask = t->depth ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT;
	c.imageSubresource.mipLevel = level;
	c.imageSubresource.baseArrayLayer = layer;
	c.imageSubresource.layerCount = 1;
	c.imageExtent.width = width;
	c.imageExtent.height = height;
	c.imageExtent.depth = depth ? depth : 1;
	vkCmdCopyBufferToImage(P.cb, P.up_buf, t->image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &c);
}

static void swap_copy(uint8_t *to, const uint8_t *from, uint32_t bytes, uint32_t swap)
{
	uint32_t i, k;
	if (swap < 2) {
		memcpy(to, from, bytes);
		return;
	}
	for (i = 0; i + swap <= bytes; i += swap)
		for (k = 0; k < swap; k++)
			to[i + k] = from[i + swap - 1 - k];
}

/* BYTES of guest memory at EA into the upload buffer at OFFSET, every SWAP bytes reversed (0, 1: none) */
void CTIL_N(host_vkp_put_guest)(uint32_t offset, uint32_t ea, uint32_t bytes, uint32_t swap)
{
	if ((uint64_t)offset + bytes > UPLOAD_SIZE || (uint64_t)ea + bytes > 0x100000000ull)
		return;
	swap_copy(P.up_ptr + offset, CTIL_N(mem) + ea, bytes, swap);
}

/* record a copy of WIDTH x HEIGHT texels of level 0, layer 0 of IMAGE (its depth aspect for a
   depth image) to the write-back buffer at OFFSET -> 0, or -1 when it does not fit */
int32_t CTIL_N(host_vkp_read_image)(uint32_t image, uint32_t width, uint32_t height, uint32_t offset,
	uint32_t texel_bytes)
{
	struct target *t;
	VkBufferImageCopy c;
	VkImageLayout was;
	if (image == 0 || image > P.nimg || !P.img[image - 1].image)
		return -1;
	if ((uint64_t)offset + (uint64_t)width * height * texel_bytes > WRITEBACK_SIZE)
		return -1;
	t = &P.img[image - 1];
	was = t->layout;
	CTIL_N(host_vkp_image_use)(image, 2);
	memset(&c, 0, sizeof c);
	c.bufferOffset = offset;
	c.imageSubresource.aspectMask = t->depth ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT;
	c.imageSubresource.layerCount = 1;
	c.imageExtent.width = width;
	c.imageExtent.height = height;
	c.imageExtent.depth = 1;
	vkCmdCopyImageToBuffer(P.cb, t->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, P.wb_buf, 1, &c);
	barrier(P.cb, t->image, t->format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, was);
	t->layout = was;
	return 0;
}

/* wait until the GPU has run every submitted frame (the write-back buffer is then filled) */
void CTIL_N(host_vkp_wait)(void)
{
	if (P.open && P.submitted) {
		vkWaitForFences(P.dev, 1, &P.fence, VK_TRUE, UINT64_MAX);
		vkResetFences(P.dev, 1, &P.fence);
		P.submitted = 0;
	}
}

/* BYTES of the write-back buffer at OFFSET into guest memory at EA, every SWAP bytes reversed */
void CTIL_N(host_vkp_get_guest)(uint32_t ea, uint32_t offset, uint32_t bytes, uint32_t swap)
{
	if ((uint64_t)offset + bytes > WRITEBACK_SIZE || (uint64_t)ea + bytes > 0x100000000ull)
		return;
	swap_copy(CTIL_N(mem) + ea, P.wb_ptr + offset, bytes, swap);
}

/* a word of the write-back buffer (little-endian), BYTES 1, 2 or 4 */
uint32_t CTIL_N(host_vkp_get)(uint32_t offset, uint32_t bytes)
{
	uint32_t v = 0;
	if ((uint64_t)offset + bytes > WRITEBACK_SIZE || bytes > 4)
		return 0;
	memcpy(&v, P.wb_ptr + offset, bytes);
	return v;
}

/* ---- the rasterizers' memory ---------------------------------------------------------------------
   A GPU that keeps its frame buffer and textures in one memory of its own (the PS1's VRAM) is
   drawn by compute shaders (src/present/raster.lisp) into an R16_UINT storage image of that
   memory, kept in the GENERAL layout. A dispatch reads its parameters from the upload buffer at a
   dynamic offset (binding 1); a display shader writes the output picture (binding 2, RGBA8), which
   frame_end shows like any image. */

#define RASTER_PARAMS_BYTES 1024

/* the memory: WIDTH x HEIGHT halfwords, zero -> 0, or negative */
int32_t CTIL_N(host_vkp_raster_open)(uint32_t width, uint32_t height)
{
	VkDescriptorSetLayoutBinding b[3];
	VkDescriptorSetLayoutCreateInfo dl;
	VkDescriptorPoolSize ps[3];
	VkDescriptorPoolCreateInfo pi;
	VkDescriptorSetAllocateInfo ai;
	VkPipelineLayoutCreateInfo li;
	VkImageViewCreateInfo vi;
	VkDescriptorImageInfo ii;
	VkDescriptorBufferInfo bi;
	VkWriteDescriptorSet w[2];
	VkClearColorValue zero;
	VkImageSubresourceRange range;
	VkCommandBuffer cb;
	uint32_t i;
	if (!P.open)
		return -1;
	if (P.raster.image)
		return 0;
	if (make_image(&P.raster, width, height, VK_FORMAT_R16_UINT, VK_IMAGE_USAGE_STORAGE_BIT |
		    VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT))
		return -1;
	memset(&vi, 0, sizeof vi);
	vi.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO;
	vi.image = P.raster.image;
	vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
	vi.format = VK_FORMAT_R16_UINT;
	vi.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	vi.subresourceRange.levelCount = 1;
	vi.subresourceRange.layerCount = 1;
	if (vkCreateImageView(P.dev, &vi, NULL, &P.raster.view) != VK_SUCCESS)
		return -1;
	memset(b, 0, sizeof b);
	for (i = 0; i < 3; i++) {
		b[i].binding = i;
		b[i].descriptorCount = 1;
		b[i].stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;
	}
	b[0].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	b[1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
	b[2].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	memset(&dl, 0, sizeof dl);
	dl.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
	dl.bindingCount = 3;
	dl.pBindings = b;
	if (vkCreateDescriptorSetLayout(P.dev, &dl, NULL, &P.raster_set_layout) != VK_SUCCESS)
		return -1;
	memset(&li, 0, sizeof li);
	li.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
	li.setLayoutCount = 1;
	li.pSetLayouts = &P.raster_set_layout;
	if (vkCreatePipelineLayout(P.dev, &li, NULL, &P.raster_layout) != VK_SUCCESS)
		return -1;
	ps[0].type = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	ps[0].descriptorCount = 2;
	ps[1].type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
	ps[1].descriptorCount = 1;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
	pi.maxSets = 1;
	pi.poolSizeCount = 2;
	pi.pPoolSizes = ps;
	if (vkCreateDescriptorPool(P.dev, &pi, NULL, &P.raster_pool) != VK_SUCCESS)
		return -1;
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
	ai.descriptorPool = P.raster_pool;
	ai.descriptorSetCount = 1;
	ai.pSetLayouts = &P.raster_set_layout;
	if (vkAllocateDescriptorSets(P.dev, &ai, &P.raster_set) != VK_SUCCESS)
		return -1;
	memset(&ii, 0, sizeof ii);
	ii.imageView = P.raster.view;
	ii.imageLayout = VK_IMAGE_LAYOUT_GENERAL;
	bi.buffer = P.up_buf;
	bi.offset = 0;
	bi.range = RASTER_PARAMS_BYTES;
	memset(w, 0, sizeof w);
	w[0].sType = w[1].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
	w[0].dstSet = w[1].dstSet = P.raster_set;
	w[0].dstBinding = 0;
	w[0].descriptorCount = 1;
	w[0].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	w[0].pImageInfo = &ii;
	w[1].dstBinding = 1;
	w[1].descriptorCount = 1;
	w[1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
	w[1].pBufferInfo = &bi;
	vkUpdateDescriptorSets(P.dev, 2, w, 0, NULL);
	memset(&zero, 0, sizeof zero);
	memset(&range, 0, sizeof range);
	range.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	range.levelCount = 1;
	range.layerCount = 1;
	cb = one_shot_begin();
	barrier(cb, P.raster.image, P.raster.format, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
	vkCmdClearColorImage(cb, P.raster.image, VK_IMAGE_LAYOUT_GENERAL, &zero, 1, &range);
	one_shot_end(cb);
	P.raster.layout = VK_IMAGE_LAYOUT_GENERAL;
	return 0;
}

uint64_t CTIL_N(host_vkp_raster_layout)(void)
{
	return (uint64_t)(uintptr_t)P.raster_layout;
}

/* a compute pipeline of shader MODULE (entry "main") in the raster layout -> its handle, 0 on failure */
uint64_t CTIL_N(host_vkp_raster_pipeline)(uint64_t module)
{
	VkComputePipelineCreateInfo ci;
	VkPipeline pipe;
	VkResult r;
	if (!P.raster_layout || !module) {
		fprintf(stderr, "present: raster pipeline: no %s\n", module ? "layout" : "shader module");
		return 0;
	}
	memset(&ci, 0, sizeof ci);
	ci.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
	ci.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
	ci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
	ci.stage.module = (VkShaderModule)(uintptr_t)module;
	ci.stage.pName = "main";
	ci.layout = P.raster_layout;
	r = vkCreateComputePipelines(P.dev, VK_NULL_HANDLE, 1, &ci, NULL, &pipe);
	if (r != VK_SUCCESS) {
		fail("vkCreateComputePipelines", r);
		return 0;
	}
	return (uint64_t)(uintptr_t)pipe;
}

/* in the frame: PIPELINE over GX x GY workgroups with the parameters at OFFSET of the upload
   buffer; what it wrote is seen by what follows */
void CTIL_N(host_vkp_raster_dispatch)(uint64_t pipeline, uint32_t offset, uint32_t gx, uint32_t gy)
{
	VkMemoryBarrier mb;
	if (!P.raster_layout || !pipeline || gx == 0 || gy == 0)
		return;
	CTIL_N(host_vkp_frame_begin)();
	vkCmdBindPipeline(P.cb, VK_PIPELINE_BIND_POINT_COMPUTE, (VkPipeline)(uintptr_t)pipeline);
	vkCmdBindDescriptorSets(P.cb, VK_PIPELINE_BIND_POINT_COMPUTE, P.raster_layout, 0, 1, &P.raster_set, 1,
		&offset);
	vkCmdDispatch(P.cb, gx, gy, 1);
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	mb.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
	mb.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_READ_BIT |
		VK_ACCESS_TRANSFER_WRITE_BIT;
	vkCmdPipelineBarrier(P.cb, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
		VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &mb, 0, NULL, 0, NULL);
}

static void raster_transfer_barrier(void)
{
	VkMemoryBarrier mb;
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	mb.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT | VK_ACCESS_SHADER_WRITE_BIT;
	mb.dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_READ_BIT |
		VK_ACCESS_TRANSFER_WRITE_BIT;
	vkCmdPipelineBarrier(P.cb, VK_PIPELINE_STAGE_TRANSFER_BIT | VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
		VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &mb, 0, NULL, 0, NULL);
}

/* the upload buffer at OFFSET (W x H halfwords, rows packed) into the memory at (X, Y) */
void CTIL_N(host_vkp_raster_upload)(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t offset)
{
	VkBufferImageCopy c;
	if (!P.raster.image || w == 0 || h == 0 || x + w > P.raster.width || y + h > P.raster.height)
		return;
	CTIL_N(host_vkp_frame_begin)();
	memset(&c, 0, sizeof c);
	c.bufferOffset = offset;
	c.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	c.imageSubresource.layerCount = 1;
	c.imageOffset.x = (int32_t)x;
	c.imageOffset.y = (int32_t)y;
	c.imageExtent.width = w;
	c.imageExtent.height = h;
	c.imageExtent.depth = 1;
	vkCmdCopyBufferToImage(P.cb, P.up_buf, P.raster.image, VK_IMAGE_LAYOUT_GENERAL, 1, &c);
	raster_transfer_barrier();
}

/* the memory's rectangle (X, Y, W, H) into the write-back buffer at OFFSET, rows packed -> 0, or -1
   when it does not fit (host_vkp_flush and host_vkp_wait, then host_vkp_get read it) */
int32_t CTIL_N(host_vkp_raster_read)(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t offset)
{
	VkBufferImageCopy c;
	if (!P.raster.image || x + w > P.raster.width || y + h > P.raster.height ||
	    (uint64_t)offset + (uint64_t)w * h * 2 > WRITEBACK_SIZE)
		return -1;
	CTIL_N(host_vkp_frame_begin)();
	memset(&c, 0, sizeof c);
	c.bufferOffset = offset;
	c.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	c.imageSubresource.layerCount = 1;
	c.imageOffset.x = (int32_t)x;
	c.imageOffset.y = (int32_t)y;
	c.imageExtent.width = w;
	c.imageExtent.height = h;
	c.imageExtent.depth = 1;
	vkCmdCopyImageToBuffer(P.cb, P.raster.image, VK_IMAGE_LAYOUT_GENERAL, P.wb_buf, 1, &c);
	raster_transfer_barrier();
	return 0;
}

/* the output picture, W x H RGBA8, as binding 2 (made again when its size changes) -> its image
   number, 0 on failure */
uint32_t CTIL_N(host_vkp_raster_output)(uint32_t w, uint32_t h)
{
	struct target *t;
	VkImageViewCreateInfo vi;
	VkDescriptorImageInfo ii;
	VkWriteDescriptorSet wr;
	uint32_t slot;
	if (!P.raster.image || w == 0 || h == 0)
		return 0;
	if (P.raster_out && P.img[P.raster_out - 1].width == w && P.img[P.raster_out - 1].height == h)
		return P.raster_out;
	/* the set is in the frame's commands: they run first */
	CTIL_N(host_vkp_flush)();
	CTIL_N(host_vkp_wait)();
	vkDeviceWaitIdle(P.dev);
	if (P.raster_out)
		destroy_image(&P.img[P.raster_out - 1]);
	P.raster_out = 0;
	slot = free_slot();
	if (slot >= MAX_IMAGES)
		return 0;
	t = &P.img[slot];
	if (make_image(t, w, h, VK_FORMAT_R8G8B8A8_UNORM, VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT)) {
		destroy_image(t);
		return 0;
	}
	memset(&vi, 0, sizeof vi);
	vi.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO;
	vi.image = t->image;
	vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
	vi.format = VK_FORMAT_R8G8B8A8_UNORM;
	vi.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	vi.subresourceRange.levelCount = 1;
	vi.subresourceRange.layerCount = 1;
	if (vkCreateImageView(P.dev, &vi, NULL, &t->view) != VK_SUCCESS) {
		destroy_image(t);
		return 0;
	}
	t->layers = t->levels = t->extent = 1;
	if (P.recording) {
		barrier(P.cb, t->image, t->format, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
	} else {
		VkCommandBuffer cb = one_shot_begin();
		barrier(cb, t->image, t->format, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
		one_shot_end(cb);
	}
	t->layout = VK_IMAGE_LAYOUT_GENERAL;
	memset(&ii, 0, sizeof ii);
	ii.imageView = t->view;
	ii.imageLayout = VK_IMAGE_LAYOUT_GENERAL;
	memset(&wr, 0, sizeof wr);
	wr.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
	wr.dstSet = P.raster_set;
	wr.dstBinding = 2;
	wr.descriptorCount = 1;
	wr.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	wr.pImageInfo = &ii;
	vkUpdateDescriptorSets(P.dev, 1, &wr, 0, NULL);
	if (slot == P.nimg)
		P.nimg++;
	P.raster_out = slot + 1;
	return P.raster_out;
}

/* submit what the frame recorded without showing anything (host_vkp_wait waits for it) */
void CTIL_N(host_vkp_flush)(void)
{
	VkSubmitInfo si;
	if (!P.open || !P.recording)
		return;
	vkEndCommandBuffer(P.cb);
	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	si.commandBufferCount = 1;
	si.pCommandBuffers = &P.cb;
	P.recording = 0;
	P.submitted = (vkQueueSubmit(P.queue, 1, &si, P.fence) == VK_SUCCESS);
}
