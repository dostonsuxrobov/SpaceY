shader_type spatial;
render_mode specular_schlick_ggx, cull_disabled;

// Terrain shading for the ground cap.
//
// The cap mesh is generated in vessel-relative coordinates, so its vertex
// positions say nothing about where on the planet they are. Instead each
// vertex carries its planet-fixed longitude/latitude in UV, computed on the
// CPU in double precision. That keeps the terrain locked to the ground as the
// world turns, and dodges the 32-bit precision loss that reconstructing a
// 600 km position inside the shader would cause.

uniform float ground_detail : hint_range(0.0, 1.0) = 0.0;
uniform float haze : hint_range(0.0, 1.0) = 1.0;
uniform vec3 haze_color : source_color = vec3(0.42, 0.60, 0.88);
uniform float cloud_amount : hint_range(0.0, 1.0) = 0.55;
uniform float sea_level : hint_range(0.0, 1.0) = 0.50;

float hash31(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

float vnoise(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float n000 = hash31(i);
	float n100 = hash31(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash31(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash31(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash31(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash31(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash31(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash31(i + vec3(1.0, 1.0, 1.0));
	return mix(
		mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
		mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y),
		f.z);
}

float fbm3(vec3 p) {
	float a = 0.5;
	float s = 0.0;
	float norm = 0.0;
	for (int k = 0; k < 3; k++) {
		s += a * vnoise(p);
		norm += a;
		p *= 2.03;
		a *= 0.5;
	}
	return s / norm;
}

void fragment() {
	float lon = UV.x;
	float lat = UV.y;
	float cl = cos(lat);
	vec3 d = vec3(cl * sin(lon), sin(lat), cl * cos(lon));

	float continents = fbm3(d * 2.1);
	float ridges = fbm3(d * 9.0);
	float land = continents * 0.78 + ridges * 0.22;

	// These albedos are deliberately brighter than physical water and rock.
	// Real ocean reflects only a few percent and reads blue almost entirely
	// through scattered skylight, which this shader does not model -- so a
	// physical albedo turns the planet black the moment sky ambient drops away
	// above the atmosphere.
	vec3 col;
	float wet = 0.0;
	if (land < sea_level) {
		float depth = clamp((sea_level - land) / sea_level * 1.1, 0.0, 1.0);
		col = mix(vec3(0.20, 0.46, 0.62), vec3(0.06, 0.19, 0.40), depth);
		wet = 1.0;
	} else {
		float t = (land - sea_level) / max(1.0 - sea_level, 0.001);
		col = mix(vec3(0.26, 0.44, 0.21), vec3(0.45, 0.40, 0.23), smoothstep(0.0, 0.42, t));
		col = mix(col, vec3(0.52, 0.47, 0.41), smoothstep(0.42, 0.78, t));
		col = mix(col, vec3(0.94, 0.95, 0.97), smoothstep(0.82, 1.0, t));
	}

	// Polar ice.
	float ice = smoothstep(0.74, 0.96, abs(sin(lat)));
	col = mix(col, vec3(0.90, 0.93, 0.97), ice);

	// Fine texture, faded in only when the ground is close enough to see it.
	if (ground_detail > 0.002) {
		float fine = fbm3(d * 950.0);
		col *= 1.0 + (fine - 0.5) * 0.55 * ground_detail;
	}

	// Cloud deck.
	float c = fbm3(d * 3.4 + vec3(11.0, 3.0, 5.0));
	col = mix(col, vec3(0.97, 0.98, 1.0), smoothstep(0.54, 0.74, c) * cloud_amount * 0.8);

	ALBEDO = col;
	ROUGHNESS = mix(0.88, 0.20, wet);
	SPECULAR = mix(0.30, 0.60, wet);

	// Limb haze: the grazing-angle blue that makes an atmosphere read as one.
	float fres = pow(1.0 - clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0), 3.0);
	ALBEDO = mix(ALBEDO, haze_color, clamp(fres * haze, 0.0, 0.85));
}
