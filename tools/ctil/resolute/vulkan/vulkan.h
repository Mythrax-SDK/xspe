/* vulkan.h - the vulkan resolute: Vulkan commands as host interfaces.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each define-vk-host of src/isa/vk/host.lisp is declared here. Handles
 * and pointers are passed as uint64_t (a pointer is the host address of a
 * struct the description built in its arena, src/isa/vk/arena.lisp);
 * enums, flags and VkBool32 as uint32_t; a VkResult comes back as int32_t.
 * vulkan.c implements them on the Vulkan loader. This header does not
 * include <vulkan/vulkan.h>: the generated C needs only the declarations.
 */
#ifndef CTIL_VULKAN_H
#define CTIL_VULKAN_H

#include <stdint.h>

#include "ctilrt.h"

/* the host address of the arena's bytes (src/isa/vk/arena.lisp) */
uint64_t CTIL_N(host_vk_arena_base)(uint8_t *bytes);

/* commands (src/isa/vk/host.lisp) */
void CTIL_N(host_vk_cmd_set_viewport)(uint64_t command_buffer, uint32_t first_viewport,
	uint32_t viewport_count, uint64_t p_viewports);
void CTIL_N(host_vk_cmd_set_scissor)(uint64_t command_buffer, uint32_t first_scissor,
	uint32_t scissor_count, uint64_t p_scissors);
void CTIL_N(host_vk_cmd_set_depth_test_enable)(uint64_t command_buffer, uint32_t depth_test_enable);
void CTIL_N(host_vk_cmd_set_depth_write_enable)(uint64_t command_buffer, uint32_t depth_write_enable);
void CTIL_N(host_vk_cmd_set_depth_compare_op)(uint64_t command_buffer, uint32_t depth_compare_op);
void CTIL_N(host_vk_cmd_set_cull_mode)(uint64_t command_buffer, uint32_t cull_mode);
void CTIL_N(host_vk_cmd_set_front_face)(uint64_t command_buffer, uint32_t front_face);
void CTIL_N(host_vk_cmd_set_stencil_reference)(uint64_t command_buffer, uint32_t face_mask,
	uint32_t reference);
void CTIL_N(host_vk_cmd_set_blend_constants)(uint64_t command_buffer, uint64_t blend_constants);
void CTIL_N(host_vk_cmd_set_color_blend_equation_ext)(uint64_t command_buffer,
	uint32_t first_attachment, uint32_t attachment_count, uint64_t p_color_blend_equations);
void CTIL_N(host_vk_cmd_bind_pipeline)(uint64_t command_buffer, uint32_t pipeline_bind_point,
	uint64_t pipeline);
void CTIL_N(host_vk_cmd_bind_vertex_buffers)(uint64_t command_buffer, uint32_t first_binding,
	uint32_t binding_count, uint64_t p_buffers, uint64_t p_offsets);
void CTIL_N(host_vk_cmd_bind_index_buffer)(uint64_t command_buffer, uint64_t buffer, uint64_t offset,
	uint32_t index_type);
void CTIL_N(host_vk_cmd_begin_rendering)(uint64_t command_buffer, uint64_t p_rendering_info);
void CTIL_N(host_vk_cmd_end_rendering)(uint64_t command_buffer);
void CTIL_N(host_vk_cmd_draw)(uint64_t command_buffer, uint32_t vertex_count, uint32_t instance_count,
	uint32_t first_vertex, uint32_t first_instance);
void CTIL_N(host_vk_cmd_draw_indexed)(uint64_t command_buffer, uint32_t index_count,
	uint32_t instance_count, uint32_t first_index, int32_t vertex_offset, uint32_t first_instance);
void CTIL_N(host_vk_cmd_clear_attachments)(uint64_t command_buffer, uint32_t attachment_count,
	uint64_t p_attachments, uint32_t rect_count, uint64_t p_rects);
int32_t CTIL_N(host_vk_create_shader_module)(uint64_t device, uint64_t p_create_info, uint64_t p_allocator,
	uint64_t p_shader_module);
void CTIL_N(host_vk_destroy_shader_module)(uint64_t device, uint64_t shader_module, uint64_t p_allocator);
void CTIL_N(host_vk_destroy_pipeline)(uint64_t device, uint64_t pipeline, uint64_t p_allocator);
int32_t CTIL_N(host_vk_create_graphics_pipelines)(uint64_t device, uint64_t pipeline_cache,
	uint32_t create_info_count, uint64_t p_create_infos, uint64_t p_allocator, uint64_t p_pipelines);
int32_t CTIL_N(host_vk_create_sampler)(uint64_t device, uint64_t p_create_info, uint64_t p_allocator,
	uint64_t p_sampler);
void CTIL_N(host_vk_destroy_sampler)(uint64_t device, uint64_t sampler, uint64_t p_allocator);
int32_t CTIL_N(host_vk_create_image_view)(uint64_t device, uint64_t p_create_info, uint64_t p_allocator,
	uint64_t p_view);
void CTIL_N(host_vk_destroy_image_view)(uint64_t device, uint64_t image_view, uint64_t p_allocator);
void CTIL_N(host_vk_cmd_push_descriptor_set)(uint64_t command_buffer, uint32_t pipeline_bind_point,
	uint64_t layout, uint32_t set, uint32_t descriptor_write_count, uint64_t p_descriptor_writes);

/* the device layer (present.c, src/present/hosts.lisp) */
int32_t CTIL_N(host_vkp_open)(uint32_t width, uint32_t height, uint32_t mode);
void CTIL_N(host_vkp_close)(void);
uint64_t CTIL_N(host_vkp_device)(void);
uint64_t CTIL_N(host_vkp_pipeline_layout)(void);
int32_t CTIL_N(host_vkp_poll)(void);
uint32_t CTIL_N(host_vkp_image)(uint32_t width, uint32_t height, uint32_t format);
uint64_t CTIL_N(host_vkp_image_view)(uint32_t image);
uint64_t CTIL_N(host_vkp_upload_buffer)(void);
uint32_t CTIL_N(host_vkp_upload_size)(void);
uint32_t CTIL_N(host_vkp_format_features)(uint32_t format);
void CTIL_N(host_vkp_say_depth_formats)(void);
void CTIL_N(host_vkp_say)(const char *s);
void CTIL_N(host_vkp_put8)(uint32_t offset, uint32_t value);
void CTIL_N(host_vkp_put16)(uint32_t offset, uint32_t value);
void CTIL_N(host_vkp_put32)(uint32_t offset, uint32_t value);
uint64_t CTIL_N(host_vkp_frame_begin)(void);
void CTIL_N(host_vkp_pass_barrier)(void);
void CTIL_N(host_vkp_bind_programs)(uint32_t vp_offset, uint32_t fp_offset);
uint32_t CTIL_N(host_vkp_shade_debug)(void);
int32_t CTIL_N(host_vkp_frame_end)(uint32_t image);
uint32_t CTIL_N(host_vkp_pixel)(uint32_t x, uint32_t y);
int32_t CTIL_N(host_vkp_dump)(const char *path);
uint32_t CTIL_N(host_vkp_texture)(uint32_t width, uint32_t height, uint32_t depth, uint32_t layers,
	uint32_t levels, uint32_t format, uint32_t flags);
void CTIL_N(host_vkp_image_free)(uint32_t image);
uint64_t CTIL_N(host_vkp_image_handle)(uint32_t image);
void CTIL_N(host_vkp_image_use)(uint32_t image, uint32_t use);
void CTIL_N(host_vkp_texture_copy)(uint32_t image, uint32_t level, uint32_t layer, uint32_t width,
	uint32_t height, uint32_t depth, uint32_t offset);
void CTIL_N(host_vkp_put_guest)(uint32_t offset, uint32_t ea, uint32_t bytes, uint32_t swap);
int32_t CTIL_N(host_vkp_read_image)(uint32_t image, uint32_t width, uint32_t height, uint32_t offset,
	uint32_t texel_bytes);
void CTIL_N(host_vkp_wait)(void);
void CTIL_N(host_vkp_get_guest)(uint32_t ea, uint32_t offset, uint32_t bytes, uint32_t swap);
uint32_t CTIL_N(host_vkp_get)(uint32_t offset, uint32_t bytes);
void CTIL_N(host_vkp_flush)(void);
/* the rasterizers' memory (src/present/raster.lisp) */
int32_t CTIL_N(host_vkp_raster_open)(uint32_t width, uint32_t height);
uint64_t CTIL_N(host_vkp_raster_pipeline)(uint64_t module);
void CTIL_N(host_vkp_raster_dispatch)(uint64_t pipeline, uint32_t offset, uint32_t gx, uint32_t gy);
void CTIL_N(host_vkp_raster_upload)(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t offset);
int32_t CTIL_N(host_vkp_raster_read)(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t offset);
uint32_t CTIL_N(host_vkp_raster_output)(uint32_t w, uint32_t h);

#endif
