/* SPDX-License-Identifier: GPL-3.0-or-later */
/* gpurun: run the RSX/SPIR-V differential cases (tests/isel/rsxgpu.lisp) on
 * the Vulkan device and compare with the reference interpreter.
 *
 * gpurun DIR reads DIR/cases: one line per case,
 *   NAME INVOCATIONS COMPARE-MASK ABS REL
 * and for each case DIR/NAME.spv (a compute module from the translator's
 * harness mode), NAME.u0 and NAME.u1 (the uniform banks, set 1 bindings 0
 * and 1), NAME.in (the storage buffer, set 2 binding 0: 64 vec4s per
 * invocation, inputs in slots 0..31) and NAME.want (the reference: 64 vec4s
 * per invocation). The slots of COMPARE-MASK (bit k: slot 32 + k) of every
 * invocation must agree within ABS + REL * |want|, where the reference is
 * finite and below 1e30. NAME.skip, when there is one (64 words per
 * invocation, bit c of word 32 + k: component c of slot 32 + k), names the
 * lanes whose reference went through a NaN or an infinity in the
 * interpreter: a module that does not declare SignedZeroInfNanPreserve (the
 * spec's limits) promises nothing there, so they are counted, not compared.
 * Prints one line per case; exits 1 on a mismatch, 77 (SKIP) without a device. */
#include <vulkan/vulkan.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static VkInstance inst;
static VkPhysicalDevice pd;
static VkDevice dev;
static VkQueue queue;
static uint32_t family;

/* NAME.EXT when it exists (n bytes), else NULL and n = 0 */
static void *slurp_optional(const char *dir, const char *name, const char *ext, size_t *n);

static void *slurp(const char *dir, const char *name, const char *ext, size_t *n)
{
	char path[1024];
	FILE *f;
	void *p;
	long len;
	snprintf(path, sizeof path, "%s/%s%s", dir, name, ext);
	f = fopen(path, "rb");
	if (!f) {
		fprintf(stderr, "gpurun: cannot open %s\n", path);
		exit(2);
	}
	fseek(f, 0, SEEK_END);
	len = ftell(f);
	fseek(f, 0, SEEK_SET);
	p = malloc((size_t)len + 16);
	if (fread(p, 1, (size_t)len, f) != (size_t)len) {
		fprintf(stderr, "gpurun: cannot read %s\n", path);
		exit(2);
	}
	fclose(f);
	*n = (size_t)len;
	return p;
}

static void *slurp_optional(const char *dir, const char *name, const char *ext, size_t *n)
{
	char path[1024];
	FILE *f;
	snprintf(path, sizeof path, "%s/%s%s", dir, name, ext);
	f = fopen(path, "rb");
	if (!f) {
		*n = 0;
		return NULL;
	}
	fclose(f);
	return slurp(dir, name, ext, n);
}

static int32_t memory_type(uint32_t bits, VkMemoryPropertyFlags want)
{
	VkPhysicalDeviceMemoryProperties mp;
	uint32_t i;
	vkGetPhysicalDeviceMemoryProperties(pd, &mp);
	for (i = 0; i < mp.memoryTypeCount; i++)
		if ((bits & (1u << i)) && (mp.memoryTypes[i].propertyFlags & want) == want)
			return (int32_t)i;
	return -1;
}

struct buf {
	VkBuffer b;
	VkDeviceMemory m;
	void *p;
	VkDeviceSize size;
};

static void make_buffer(struct buf *b, VkDeviceSize size, VkBufferUsageFlags usage)
{
	VkBufferCreateInfo bi;
	VkMemoryRequirements req;
	VkMemoryAllocateInfo ai;
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
	bi.size = size;
	bi.usage = usage;
	vkCreateBuffer(dev, &bi, NULL, &b->b);
	vkGetBufferMemoryRequirements(dev, b->b, &req);
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
	ai.allocationSize = req.size;
	ai.memoryTypeIndex = (uint32_t)memory_type(req.memoryTypeBits,
		VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
	vkAllocateMemory(dev, &ai, NULL, &b->m);
	vkBindBufferMemory(dev, b->b, b->m, 0);
	vkMapMemory(dev, b->m, 0, size, 0, &b->p);
	b->size = size;
}

static void free_buffer(struct buf *b)
{
	vkUnmapMemory(dev, b->m);
	vkDestroyBuffer(dev, b->b, NULL);
	vkFreeMemory(dev, b->m, NULL);
}

static int open_device(void)
{
	VkApplicationInfo app;
	VkInstanceCreateInfo ii;
	VkPhysicalDevice pds[8];
	uint32_t n = 8, i, nq = 16;
	VkQueueFamilyProperties qp[16];
	float prio = 1.0f;
	VkDeviceQueueCreateInfo qi;
	VkDeviceCreateInfo di;
	memset(&app, 0, sizeof app);
	app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
	app.apiVersion = VK_API_VERSION_1_2;
	memset(&ii, 0, sizeof ii);
	ii.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
	ii.pApplicationInfo = &app;
	if (vkCreateInstance(&ii, NULL, &inst) != VK_SUCCESS)
		return -1;
	if (vkEnumeratePhysicalDevices(inst, &n, pds) < 0 || n == 0)
		return -1;
	pd = pds[0];
	for (i = 0; i < n; i++) {
		VkPhysicalDeviceProperties pp;
		vkGetPhysicalDeviceProperties(pds[i], &pp);
		if (pp.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU) {
			pd = pds[i];
			break;
		}
	}
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &nq, qp);
	for (family = 0; family < nq; family++)
		if (qp[family].queueFlags & VK_QUEUE_COMPUTE_BIT)
			break;
	if (family == nq)
		return -1;
	memset(&qi, 0, sizeof qi);
	qi.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
	qi.queueFamilyIndex = family;
	qi.queueCount = 1;
	qi.pQueuePriorities = &prio;
	memset(&di, 0, sizeof di);
	di.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
	di.queueCreateInfoCount = 1;
	di.pQueueCreateInfos = &qi;
	if (vkCreateDevice(pd, &di, NULL, &dev) != VK_SUCCESS)
		return -1;
	vkGetDeviceQueue(dev, family, 0, &queue);
	return 0;
}

/* one case: -> 0 agreed, 1 differs, 2 could not run */
static int run_case(const char *dir, const char *name, uint32_t invocations, uint32_t mask, double abs_tol,
	double rel_tol)
{
	size_t nspv, nu0, nu1, nin, nwant;
	uint32_t *spv = slurp(dir, name, ".spv", &nspv);
	void *u0 = slurp(dir, name, ".u0", &nu0), *u1 = slurp(dir, name, ".u1", &nu1);
	void *in = slurp(dir, name, ".in", &nin);
	uint32_t *want = slurp(dir, name, ".want", &nwant);
	size_t nskip = 0;
	uint32_t *skip = slurp_optional(dir, name, ".skip", &nskip);
	uint32_t skipped = 0;
	struct buf b0, b1, bs;
	VkShaderModuleCreateInfo si;
	VkShaderModule mod;
	VkDescriptorSetLayoutBinding lb[2];
	VkDescriptorSetLayoutCreateInfo dl;
	VkDescriptorSetLayout sl[3];
	VkPipelineLayoutCreateInfo pli;
	VkPipelineLayout layout;
	VkComputePipelineCreateInfo ci;
	VkPipeline pipe;
	VkDescriptorPoolSize ps[2];
	VkDescriptorPoolCreateInfo dpi;
	VkDescriptorPool pool;
	VkDescriptorSetAllocateInfo dai;
	VkDescriptorSet sets[3];
	VkDescriptorBufferInfo dbi[3];
	VkWriteDescriptorSet w[3];
	VkCommandPoolCreateInfo cpi;
	VkCommandPool cpool;
	VkCommandBufferAllocateInfo cai;
	VkCommandBuffer cb;
	VkCommandBufferBeginInfo bi;
	VkSubmitInfo sub;
	uint32_t g, k, c, bad = 0, i;
	const float *got;
	int rc = 0;

	make_buffer(&b0, nu0, VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT);
	make_buffer(&b1, nu1, VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT);
	make_buffer(&bs, nin, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT);
	memcpy(b0.p, u0, nu0);
	memcpy(b1.p, u1, nu1);
	memcpy(bs.p, in, nin);

	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO;
	si.codeSize = nspv;
	si.pCode = spv;
	if (vkCreateShaderModule(dev, &si, NULL, &mod) != VK_SUCCESS)
		return 2;
	memset(lb, 0, sizeof lb);
	memset(&dl, 0, sizeof dl);
	dl.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
	vkCreateDescriptorSetLayout(dev, &dl, NULL, &sl[0]); /* set 0: textures, none here */
	for (i = 0; i < 2; i++) {
		lb[i].binding = i;
		lb[i].descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
		lb[i].descriptorCount = 1;
		lb[i].stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;
	}
	dl.bindingCount = 2;
	dl.pBindings = lb;
	vkCreateDescriptorSetLayout(dev, &dl, NULL, &sl[1]);
	lb[0].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
	dl.bindingCount = 1;
	vkCreateDescriptorSetLayout(dev, &dl, NULL, &sl[2]);
	memset(&pli, 0, sizeof pli);
	pli.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
	pli.setLayoutCount = 3;
	pli.pSetLayouts = sl;
	vkCreatePipelineLayout(dev, &pli, NULL, &layout);
	memset(&ci, 0, sizeof ci);
	ci.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
	ci.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
	ci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
	ci.stage.module = mod;
	ci.stage.pName = "main";
	ci.layout = layout;
	if (vkCreateComputePipelines(dev, VK_NULL_HANDLE, 1, &ci, NULL, &pipe) != VK_SUCCESS)
		return 2;
	ps[0].type = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER;
	ps[0].descriptorCount = 2;
	ps[1].type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
	ps[1].descriptorCount = 1;
	memset(&dpi, 0, sizeof dpi);
	dpi.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
	dpi.maxSets = 3;
	dpi.poolSizeCount = 2;
	dpi.pPoolSizes = ps;
	vkCreateDescriptorPool(dev, &dpi, NULL, &pool);
	memset(&dai, 0, sizeof dai);
	dai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
	dai.descriptorPool = pool;
	dai.descriptorSetCount = 3;
	dai.pSetLayouts = sl;
	vkAllocateDescriptorSets(dev, &dai, sets);
	dbi[0].buffer = b0.b, dbi[0].offset = 0, dbi[0].range = nu0;
	dbi[1].buffer = b1.b, dbi[1].offset = 0, dbi[1].range = nu1;
	dbi[2].buffer = bs.b, dbi[2].offset = 0, dbi[2].range = nin;
	memset(w, 0, sizeof w);
	for (i = 0; i < 3; i++) {
		w[i].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w[i].dstSet = sets[i < 2 ? 1 : 2];
		w[i].dstBinding = i < 2 ? i : 0;
		w[i].descriptorCount = 1;
		w[i].descriptorType = i < 2 ? VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER : VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		w[i].pBufferInfo = &dbi[i];
	}
	vkUpdateDescriptorSets(dev, 3, w, 0, NULL);
	memset(&cpi, 0, sizeof cpi);
	cpi.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
	cpi.queueFamilyIndex = family;
	vkCreateCommandPool(dev, &cpi, NULL, &cpool);
	memset(&cai, 0, sizeof cai);
	cai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
	cai.commandPool = cpool;
	cai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
	cai.commandBufferCount = 1;
	vkAllocateCommandBuffers(dev, &cai, &cb);
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
	vkBeginCommandBuffer(cb, &bi);
	vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
	vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_COMPUTE, layout, 1, 2, &sets[1], 0, NULL);
	vkCmdDispatch(cb, (invocations + 63) / 64, 1, 1);
	vkEndCommandBuffer(cb);
	memset(&sub, 0, sizeof sub);
	sub.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	sub.commandBufferCount = 1;
	sub.pCommandBuffers = &cb;
	vkQueueSubmit(queue, 1, &sub, VK_NULL_HANDLE);
	vkQueueWaitIdle(queue);

	got = (const float *)bs.p;
	for (g = 0; g < invocations && bad < 4; g++)
		for (k = 0; k < 32; k++) {
			if (!(mask & (1u << k)))
				continue;
			for (c = 0; c < 4; c++) {
				uint32_t at = (g * 64 + 32 + k) * 4 + c;
				float a = got[at], b;
				if (skip && (size_t)(g * 64 + 32 + k) < nskip / 4 && (skip[g * 64 + 32 + k] >> c & 1u)) {
					skipped++;
					continue;
				}
				memcpy(&b, &want[at], 4);
				/* a non-finite or huge reference is where IEEE arithmetic and the
				   device's (0 * inf, NaN handling, the float environment's
				   freedoms) may part: not compared */
				int ok = !isfinite(b) || fabs((double)b) > 1e30 ||
					 (isfinite(a) && fabs((double)a - (double)b) <= abs_tol + rel_tol * fabs((double)b));
				if (!ok && bad++ < 4)
					printf("%s: invocation %u slot %u.%c: got %.9g, the interpreter %.9g\n", name, g, 32 + k,
					       "xyzw"[c], (double)a, (double)b);
			}
		}
	if (bad)
		rc = 1;
	else
		printf("%s: %u invocations agree%s", name, invocations, skipped ? "" : "\n");
	if (!bad && skipped)
		printf(", %u lanes not compared (a NaN or an infinity on the interpreter's path)\n", skipped);
	vkDestroyCommandPool(dev, cpool, NULL);
	vkDestroyDescriptorPool(dev, pool, NULL);
	vkDestroyPipeline(dev, pipe, NULL);
	vkDestroyPipelineLayout(dev, layout, NULL);
	for (i = 0; i < 3; i++)
		vkDestroyDescriptorSetLayout(dev, sl[i], NULL);
	vkDestroyShaderModule(dev, mod, NULL);
	free_buffer(&b0);
	free_buffer(&b1);
	free_buffer(&bs);
	free(spv), free(u0), free(u1), free(in), free(want), free(skip);
	return rc;
}

int main(int argc, char **argv)
{
	char path[1024], name[256];
	FILE *f;
	unsigned inv, mask;
	double a, r;
	int fails = 0, cases = 0;
	if (argc != 2) {
		fprintf(stderr, "usage: gpurun DIR\n");
		return 2;
	}
	if (open_device()) {
		printf("SKIP: no Vulkan device\n");
		return 77;
	}
	snprintf(path, sizeof path, "%s/cases", argv[1]);
	f = fopen(path, "r");
	if (!f) {
		fprintf(stderr, "gpurun: no %s\n", path);
		return 2;
	}
	while (fscanf(f, "%255s %u %x %lf %lf", name, &inv, &mask, &a, &r) == 5) {
		int rc = run_case(argv[1], name, inv, mask, a, r);
		cases++;
		if (rc)
			fails++;
		if (rc == 2)
			printf("%s: could not run\n", name);
	}
	fclose(f);
	printf("%d cases, %d differ\n", cases, fails);
	vkDestroyDevice(dev, NULL);
	vkDestroyInstance(inst, NULL);
	return fails ? 1 : 0;
}
