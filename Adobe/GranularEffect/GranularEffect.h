// Granular as a Premiere Pro and After Effects effect.
#pragma once

#include "AEConfig.h"
#include "entry.h"
#include "AE_Effect.h"
#include "AE_EffectCB.h"
#include "AE_EffectCBSuites.h"
#include "AE_EffectGPUSuites.h"
#include "AE_EffectPixelFormat.h"
#include "PrSDKAESupport.h"
#include "AE_Macros.h"
#include "AEFX_SuiteHelper.h"
#include "Param_Utils.h"
#include "Smart_Utils.h"

#define GRANULAR_NAME "Granular"
#define GRANULAR_MATCH_NAME "DMCC Granular"
#define GRANULAR_CATEGORY "Stylize"
#define GRANULAR_MAJOR_VERSION 1
#define GRANULAR_MINOR_VERSION 0

enum {
    GRANULAR_INPUT = 0,
    GRANULAR_RECIPE,
    GRANULAR_GRAIN,
    GRANULAR_HALATION,
    GRANULAR_DIFFUSION,
    GRANULAR_LIGHT,
    GRANULAR_SEED,
    GRANULAR_NUM_PARAMS
};

extern "C" {
DllExport PF_Err EffectMain(PF_Cmd cmd, PF_InData *in_data, PF_OutData *out_data,
                            PF_ParamDef *params[], PF_LayerDef *output, void *extra);
}
