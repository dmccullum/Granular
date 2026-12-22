// Granular as a Premiere Pro and After Effects effect. The look itself is
// GranularCore's, reached through the C bridge in GranularEffectBridge.h;
// this file only speaks the host's effect API.

#include "GranularEffect.h"
#include "GranularEffectBridge.h"

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <os/log.h>
#include <libgen.h>
#include <math.h>
#include <stdlib.h>
#include <string>
#include <vector>

// `log stream --level debug --predicate 'subsystem == "com.danielmccullum.Granular.AdobeEffect"'`
static os_log_t Log() {
    static os_log_t log = os_log_create("com.danielmccullum.Granular.AdobeEffect", "effect");
    return log;
}

static void *gEffect = nullptr;
static std::string gRecipeChoices;
static A_long gRecipeCount = 0;

static bool IsPremiere(const PF_InData *in_data) { return in_data->appl_id == 'PrMr'; }

/// GranularCore's kernels and color stocks, inside this plug-in's bundle.
static std::string ResourceBundlePath() {
    Dl_info info;
    if (!dladdr((const void *)&EffectMain, &info) || !info.dli_fname) return "";
    // .../Granular.plugin/Contents/MacOS/Granular
    std::string binary(info.dli_fname);
    std::string macOS = binary.substr(0, binary.find_last_of('/'));
    std::string contents = macOS.substr(0, macOS.find_last_of('/'));
    return contents + "/Resources/Granular_GranularCore.bundle";
}

static PF_Err LoadEffect(PF_OutData *out_data) {
    if (gEffect) return PF_Err_NONE;
    @autoreleasepool {
        gEffect = granular_effect_create(ResourceBundlePath().c_str());
    }
    if (!gEffect) {
        snprintf(out_data->return_msg, sizeof(out_data->return_msg), "Granular couldn't load its film looks.");
        return PF_Err_INTERNAL_STRUCT_DAMAGED;
    }
    gRecipeCount = granular_effect_recipe_count(gEffect);
    gRecipeChoices.clear();
    for (A_long i = 0; i < gRecipeCount; ++i) {
        char name[128];
        granular_effect_recipe_name(gEffect, (int32_t)i, name, sizeof(name));
        std::string item(name);
        // '|' separates popup items and a leading "(-" makes a divider.
        for (char &c : item) if (c == '|') c = '/';
        if (item.rfind("(", 0) == 0) item.insert(0, " ");
        if (item.empty()) item = "Recipe";
        if (i) gRecipeChoices += "|";
        gRecipeChoices += item;
    }
    return PF_Err_NONE;
}

static PF_Err About(PF_InData *in_data, PF_OutData *out_data) {
    snprintf(out_data->return_msg, sizeof(out_data->return_msg), "%s, v%d.%d\rFilm looks from Granular: color, grain, halation and diffusion.",
               GRANULAR_NAME, GRANULAR_MAJOR_VERSION, GRANULAR_MINOR_VERSION);
    return PF_Err_NONE;
}

static PF_Err GlobalSetup(PF_InData *in_data, PF_OutData *out_data) {
    PF_Err err = LoadEffect(out_data);
    out_data->my_version = PF_VERSION(GRANULAR_MAJOR_VERSION, GRANULAR_MINOR_VERSION, 0, PF_Stage_DEVELOP, 1);
    // Grain changes every frame, so the output varies with time alone.
    out_data->out_flags = PF_OutFlag_DEEP_COLOR_AWARE | PF_OutFlag_NON_PARAM_VARY;
    out_data->out_flags2 = PF_OutFlag2_FLOAT_COLOR_AWARE | PF_OutFlag2_SUPPORTS_SMART_RENDER |
                           PF_OutFlag2_SUPPORTS_THREADED_RENDERING;
    if (IsPremiere(in_data)) {
        AEFX_SuiteScoper<PF_PixelFormatSuite1> formats(in_data, kPFPixelFormatSuite, kPFPixelFormatSuiteVersion1,
                                                      out_data);
        (*formats->ClearSupportedPixelFormats)(in_data->effect_ref);
        (*formats->AddSupportedPixelFormat)(in_data->effect_ref, PrPixelFormat_BGRA_4444_32f);
        (*formats->AddSupportedPixelFormat)(in_data->effect_ref, PrPixelFormat_BGRA_4444_8u);
    } else {
        out_data->out_flags2 |= PF_OutFlag2_SUPPORTS_GPU_RENDER_F32;
    }
    return err;
}

static PF_Err ParamsSetup(PF_InData *in_data, PF_OutData *out_data) {
    PF_Err err = LoadEffect(out_data);
    if (err) return err;
    PF_ParamDef def;

    AEFX_CLR_STRUCT(def);
    A_long defaultRecipe = granular_effect_default_recipe(gEffect) + 1;
    PF_ADD_POPUP("Recipe", (A_short)gRecipeCount, (A_short)defaultRecipe, gRecipeChoices.c_str(), GRANULAR_RECIPE);

    const char *strengths[] = {"Grain", "Halation", "Diffusion", "Light"};
    const A_long ids[] = {GRANULAR_GRAIN, GRANULAR_HALATION, GRANULAR_DIFFUSION, GRANULAR_LIGHT};
    for (int i = 0; i < 4; ++i) {
        PF_ADD_FLOAT_SLIDERX(strengths[i], 0, 200, 0, 200, 100, PF_Precision_INTEGER, PF_ValueDisplayFlag_PERCENT, 0,
                             ids[i]);
    }

    AEFX_CLR_STRUCT(def);
    PF_ADD_SLIDER("Grain Seed", 0, 10000, 0, 100, 0, GRANULAR_SEED);

    out_data->num_params = GRANULAR_NUM_PARAMS;
    return err;
}

static uint64_t FrameIndex(const PF_InData *in_data) {
    if (in_data->time_step <= 0 || in_data->current_time < 0) return 0;
    return (uint64_t)llround((double)in_data->current_time / (double)in_data->time_step);
}

/// The settings from parameter values, however the host handed them over.
static GranularEffectSettings MakeSettings(const PF_InData *in_data, A_long recipe, double grain, double halation,
                                           double diffusion, double light, A_long seed) {
    GranularEffectSettings s = {};
    s.recipe = (int32_t)(recipe - 1);
    s.grain = (float)(grain / 100.0);
    s.halation = (float)(halation / 100.0);
    s.diffusion = (float)(diffusion / 100.0);
    s.light = (float)(light / 100.0);
    s.seed_offset = (uint32_t)seed;
    s.frame = FrameIndex(in_data);
    s.straight_alpha = IsPremiere(in_data) ? 1 : 0;
    return s;
}

// MARK: GPU

static PF_Err GPUDeviceSetup(PF_InData *in_data, PF_OutData *out_data, PF_GPUDeviceSetupExtra *extra) {
    os_log_debug(Log(), "gpu device setup framework %d", (int)extra->input->what_gpu);
    if (extra->input->what_gpu == PF_GPU_Framework_METAL && gEffect) {
        out_data->out_flags2 = PF_OutFlag2_SUPPORTS_GPU_RENDER_F32;
    }
    return PF_Err_NONE;
}

// MARK: Smart render (After Effects, and Premiere Pro on the GPU)

static void DisposeSettings(void *data) { free(data); }

static PF_Err PreRender(PF_InData *in_data, PF_OutData *out_data, PF_PreRenderExtra *extra) {
    PF_Err err = PF_Err_NONE;
    PF_RenderRequest request = extra->input->output_request;
    PF_CheckoutResult checkout;
    // The host picks the GPU or the CPU afterward; GPUDeviceSetup only accepts Metal.
    extra->output->flags |= PF_RenderOutputFlag_GPU_RENDER_POSSIBLE;

    PF_ParamDef values[GRANULAR_NUM_PARAMS];
    for (A_long i = GRANULAR_RECIPE; i < GRANULAR_NUM_PARAMS && !err; ++i) {
        AEFX_CLR_STRUCT(values[i]);
        err = PF_CHECKOUT_PARAM(in_data, i, in_data->current_time, in_data->time_step, in_data->time_scale, &values[i]);
    }
    if (err) return err;
    auto *settings = (GranularEffectSettings *)malloc(sizeof(GranularEffectSettings));
    if (!settings) err = PF_Err_OUT_OF_MEMORY;
    if (!err) {
        *settings = MakeSettings(in_data, values[GRANULAR_RECIPE].u.pd.value, values[GRANULAR_GRAIN].u.fs_d.value,
                                 values[GRANULAR_HALATION].u.fs_d.value, values[GRANULAR_DIFFUSION].u.fs_d.value,
                                 values[GRANULAR_LIGHT].u.fs_d.value, values[GRANULAR_SEED].u.sd.value);
        extra->output->pre_render_data = settings;
        extra->output->delete_pre_render_data_func = DisposeSettings;
    }
    for (A_long i = GRANULAR_RECIPE; i < GRANULAR_NUM_PARAMS; ++i) {
        PF_CHECKIN_PARAM(in_data, &values[i]);
    }
    ERR(extra->cb->checkout_layer(in_data->effect_ref, GRANULAR_INPUT, GRANULAR_INPUT, &request,
                                  in_data->current_time, in_data->time_step, in_data->time_scale, &checkout));
    UnionLRect(&checkout.result_rect, &extra->output->result_rect);
    UnionLRect(&checkout.max_result_rect, &extra->output->max_result_rect);
    return err;
}

/// After Effects' 16-bit pixels run 0 to 32768; develop them as float.
static PF_Err RenderARGB64(PF_EffectWorld *input, PF_EffectWorld *output, const GranularEffectSettings *settings) {
    const A_long width = MIN(input->width, output->width), height = MIN(input->height, output->height);
    std::vector<float> source((size_t)width * height * 4), developed(source.size());
    for (A_long y = 0; y < height; ++y) {
        auto *row = (const PF_Pixel16 *)((const char *)input->data + y * input->rowbytes);
        float *to = &source[(size_t)y * width * 4];
        for (A_long x = 0; x < width; ++x) {
            to[x * 4 + 0] = row[x].alpha / 32768.0f;
            to[x * 4 + 1] = row[x].red / 32768.0f;
            to[x * 4 + 2] = row[x].green / 32768.0f;
            to[x * 4 + 3] = row[x].blue / 32768.0f;
        }
    }
    int64_t rowBytes = (int64_t)width * 16;
    if (granular_effect_render_bitmap(gEffect, source.data(), rowBytes, developed.data(), rowBytes, width, height,
                                      GranularPixelARGBFloat, settings)) {
        return PF_Err_INTERNAL_STRUCT_DAMAGED;
    }
    auto clamp = [](float v) { return (A_u_short)lroundf(fminf(fmaxf(v, 0.0f), 1.0f) * 32768.0f); };
    for (A_long y = 0; y < height; ++y) {
        auto *row = (PF_Pixel16 *)((char *)output->data + y * output->rowbytes);
        const float *from = &developed[(size_t)y * width * 4];
        for (A_long x = 0; x < width; ++x) {
            row[x].alpha = clamp(from[x * 4 + 0]);
            row[x].red = clamp(from[x * 4 + 1]);
            row[x].green = clamp(from[x * 4 + 2]);
            row[x].blue = clamp(from[x * 4 + 3]);
        }
    }
    return PF_Err_NONE;
}

static PF_Err RenderBitmap(PF_PixelFormat format, PF_EffectWorld *input, PF_EffectWorld *output,
                           const GranularEffectSettings *settings) {
    if (!input->data || !output->data || input->rowbytes <= 0 || output->rowbytes <= 0) {
        return PF_Err_BAD_CALLBACK_PARAM;
    }
    int32_t bridgeFormat;
    switch (format) {
    case PF_PixelFormat_ARGB32: bridgeFormat = GranularPixelARGB8; break;
    case PF_PixelFormat_ARGB128: bridgeFormat = GranularPixelARGBFloat; break;
    case PF_PixelFormat_ARGB64: return RenderARGB64(input, output, settings);
    case PrPixelFormat_BGRA_4444_8u: bridgeFormat = GranularPixelBGRA8; break;
    case PrPixelFormat_BGRA_4444_32f: bridgeFormat = GranularPixelBGRAFloat; break;
    default: return PF_Err_UNRECOGNIZED_PARAM_TYPE;
    }
    if (granular_effect_render_bitmap(gEffect, input->data, input->rowbytes, output->data, output->rowbytes,
                                      MIN(input->width, output->width), MIN(input->height, output->height),
                                      bridgeFormat, settings)) {
        return PF_Err_INTERNAL_STRUCT_DAMAGED;
    }
    return PF_Err_NONE;
}

static PF_Err RenderMetal(PF_InData *in_data, PF_OutData *out_data, PF_SmartRenderExtra *extra,
                          PF_EffectWorld *input, PF_EffectWorld *output, const GranularEffectSettings *settings) {
    PF_Err err = PF_Err_NONE;
    AEFX_SuiteScoper<PF_GPUDeviceSuite1> gpu(in_data, kPFGPUDeviceSuite, kPFGPUDeviceSuiteVersion1, out_data);
    PF_GPUDeviceInfo device;
    AEFX_CLR_STRUCT(device);
    ERR(gpu->GetDeviceInfo(in_data->effect_ref, extra->input->device_index, &device));
    void *source = nullptr, *destination = nullptr;
    ERR(gpu->GetGPUWorldData(in_data->effect_ref, input, &source));
    ERR(gpu->GetGPUWorldData(in_data->effect_ref, output, &destination));
    if (!err && granular_effect_render_metal(gEffect, device.command_queuePV, source, input->rowbytes, destination,
                                             output->rowbytes, MIN(input->width, output->width),
                                             MIN(input->height, output->height), settings)) {
        err = PF_Err_INTERNAL_STRUCT_DAMAGED;
    }
    return err;
}

static PF_Err SmartRender(PF_InData *in_data, PF_OutData *out_data, PF_SmartRenderExtra *extra, bool onGPU) {
    PF_Err err = PF_Err_NONE, err2 = PF_Err_NONE;
    auto *settings = (const GranularEffectSettings *)extra->input->pre_render_data;
    if (!settings || !gEffect) return PF_Err_INTERNAL_STRUCT_DAMAGED;
    PF_EffectWorld *input = nullptr, *output = nullptr;
    ERR(extra->cb->checkout_layer_pixels(in_data->effect_ref, GRANULAR_INPUT, &input));
    ERR(extra->cb->checkout_output(in_data->effect_ref, &output));
    if (!err && input && output) {
        AEFX_SuiteScoper<PF_WorldSuite2> worlds(in_data, kPFWorldSuite, kPFWorldSuiteVersion2, out_data);
        PF_PixelFormat format = PF_PixelFormat_INVALID;
        ERR(worlds->PF_GetPixelFormat(input, &format));
        os_log_debug(Log(), "smart render gpu=%d format %{public}.4s %dx%d rowbytes %d -> %dx%d rowbytes %d", onGPU,
                     (const char *)&format, (int)input->width, (int)input->height, (int)input->rowbytes,
                     (int)output->width, (int)output->height, (int)output->rowbytes);
        @autoreleasepool {
            if (!err && onGPU) {
                err = format == PF_PixelFormat_GPU_BGRA128
                          ? RenderMetal(in_data, out_data, extra, input, output, settings)
                          : PF_Err_UNRECOGNIZED_PARAM_TYPE;
            } else if (!err) {
                err = RenderBitmap(format, input, output, settings);
            }
        }
    }
    ERR2(extra->cb->checkin_layer_pixels(in_data->effect_ref, GRANULAR_INPUT));
    return err;
}

// MARK: Render (Premiere Pro on the CPU)

static PF_Err Render(PF_InData *in_data, PF_OutData *out_data, PF_ParamDef *params[], PF_LayerDef *output) {
    if (!gEffect) return PF_Err_INTERNAL_STRUCT_DAMAGED;
    PF_Err err = PF_Err_NONE;
    GranularEffectSettings settings = MakeSettings(
        in_data, params[GRANULAR_RECIPE]->u.pd.value, params[GRANULAR_GRAIN]->u.fs_d.value,
        params[GRANULAR_HALATION]->u.fs_d.value, params[GRANULAR_DIFFUSION]->u.fs_d.value,
        params[GRANULAR_LIGHT]->u.fs_d.value, params[GRANULAR_SEED]->u.sd.value);
    AEFX_SuiteScoper<PF_WorldSuite2> worlds(in_data, kPFWorldSuite, kPFWorldSuiteVersion2, out_data);
    PF_PixelFormat format = PF_PixelFormat_INVALID;
    ERR(worlds->PF_GetPixelFormat(output, &format));
    os_log_debug(Log(), "render format %{public}.4s %dx%d rowbytes %d", (const char *)&format, (int)output->width,
                 (int)output->height, (int)output->rowbytes);
    @autoreleasepool {
        ERR(RenderBitmap(format, &params[GRANULAR_INPUT]->u.ld, output, &settings));
    }
    return err;
}

extern "C" DllExport PF_Err PluginDataEntryFunction2(PF_PluginDataPtr inPtr, PF_PluginDataCB2 callback,
                                                     SPBasicSuite *basic, const char *hostName,
                                                     const char *hostVersion) {
    PF_Err result = PF_Err_INVALID_CALLBACK;
    result = PF_REGISTER_EFFECT_EXT2(inPtr, callback, GRANULAR_NAME, GRANULAR_MATCH_NAME, GRANULAR_CATEGORY,
                                     AE_RESERVED_INFO, "EffectMain", "https://apps.danielm.cc/granular");
    return result;
}

PF_Err EffectMain(PF_Cmd cmd, PF_InData *in_data, PF_OutData *out_data, PF_ParamDef *params[], PF_LayerDef *output,
                  void *extra) {
    PF_Err err = PF_Err_NONE;
    os_log_debug(Log(), "cmd %d app %{public}.4s", (int)cmd, (const char *)&in_data->appl_id);
    try {
        switch (cmd) {
        case PF_Cmd_ABOUT: err = About(in_data, out_data); break;
        case PF_Cmd_GLOBAL_SETUP: err = GlobalSetup(in_data, out_data); break;
        case PF_Cmd_PARAMS_SETUP: err = ParamsSetup(in_data, out_data); break;
        case PF_Cmd_GPU_DEVICE_SETUP:
            err = GPUDeviceSetup(in_data, out_data, (PF_GPUDeviceSetupExtra *)extra);
            break;
        case PF_Cmd_GPU_DEVICE_SETDOWN: break;
        case PF_Cmd_RENDER: err = Render(in_data, out_data, params, output); break;
        case PF_Cmd_SMART_PRE_RENDER: err = PreRender(in_data, out_data, (PF_PreRenderExtra *)extra); break;
        case PF_Cmd_SMART_RENDER: err = SmartRender(in_data, out_data, (PF_SmartRenderExtra *)extra, false); break;
        case PF_Cmd_SMART_RENDER_GPU: err = SmartRender(in_data, out_data, (PF_SmartRenderExtra *)extra, true); break;
        default: break;
        }
    } catch (PF_Err &thrown) {
        err = thrown;
    } catch (...) {
        err = PF_Err_INTERNAL_STRUCT_DAMAGED;
    }
    if (err) os_log_error(Log(), "cmd %d failed: %d", (int)cmd, (int)err);
    return err;
}
