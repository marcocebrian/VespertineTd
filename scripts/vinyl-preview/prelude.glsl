#version 300 es
// The Vinyl preview's WebGL half of the shared dialect (see VisualizerVinylShaders.swift).
// SPDX-License-Identifier: GPL-3.0-or-later
precision highp float;
precision highp int;
#define VY_FN
#define VY_ART_PARAM
#define VY_ART_ARG
#define VY_ART(uv) texture(uArt, uv)
#define float2 vec2
#define float3 vec3
#define float4 vec4
#define saturate(x) clamp(x, 0.0, 1.0)
#define atan2 atan
uniform sampler2D uArt;
