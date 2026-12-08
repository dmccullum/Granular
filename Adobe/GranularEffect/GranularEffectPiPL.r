#include "AEConfig.h"
#include "AE_EffectVers.h"
#include "AE_General.r"

resource 'PiPL' (16000) {
	{
		Kind { AEEffect },
		Name { "Granular" },
		Category { "Stylize" },
		CodeMacIntel64 { "EffectMain" },
		CodeMacARM64 { "EffectMain" },
		AE_PiPL_Version { 2, 0 },
		AE_Effect_Spec_Version { PF_PLUG_IN_VERSION, PF_PLUG_IN_SUBVERS },
		AE_Effect_Version { 524289 },	/* 1.0, PF_VERSION(1, 0, 0, PF_Stage_DEVELOP, 1) */
		AE_Effect_Info_Flags { 0 },
		/* PF_OutFlag_DEEP_COLOR_AWARE | PF_OutFlag_NON_PARAM_VARY */
		AE_Effect_Global_OutFlags { 0x2000004 },
		/* FLOAT_COLOR_AWARE | SUPPORTS_SMART_RENDER | SUPPORTS_GPU_RENDER_F32 | SUPPORTS_THREADED_RENDERING */
		AE_Effect_Global_OutFlags_2 { 0xA001400 },
		AE_Effect_Match_Name { "DMCC Granular" },
		AE_Reserved_Info { 0 },
		AE_Effect_Support_URL { "https://apps.danielm.cc/granular" }
	}
};
