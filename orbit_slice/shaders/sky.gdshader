shader_type sky;

// Procedural sky: a Rayleigh-ish gradient that thins out with altitude and
// hands over to a star field, plus a sun disc. `atmo` is driven from the
// vessel's altitude, `up_dir` from its radial direction, so the horizon
// glow always sits where the horizon actually is.

uniform vec3 up_dir = vec3(0.0, 0.0, 1.0);
uniform vec3 sun_dir = vec3(0.30, 0.35, 0.90);
uniform float atmo : hint_range(0.0, 1.0) = 1.0;
uniform float star_gain : hint_range(0.0, 4.0) = 1.0;

float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.yzx + 33.33);
	return fract((p.x + p.y) * p.z);
}

void sky() {
	vec3 d = normalize(EYEDIR);
	vec3 s = normalize(sun_dir);
	vec3 u = normalize(up_dir);

	// --- star field: one candidate star per cell of a direction-space grid ---
	vec3 g = d * 260.0;
	vec3 cell = floor(g);
	vec3 f = fract(g);
	float h = hash13(cell);
	float stars = 0.0;
	vec3 star_col = vec3(1.0);
	if (h > 0.9805) {
		vec3 off = vec3(hash13(cell + 11.3), hash13(cell + 27.7), hash13(cell + 43.1));
		float dist = length(f - off);
		float mag = 0.30 + 0.70 * fract(h * 91.7);
		stars = smoothstep(0.17, 0.0, dist) * mag;
		star_col = mix(vec3(0.72, 0.80, 1.0), vec3(1.0, 0.88, 0.70), fract(h * 57.3));
	}

	// --- sun disc ---
	float sd = max(dot(d, s), 0.0);
	vec3 sun = vec3(1.0, 0.96, 0.88) * smoothstep(0.99930, 0.99968, sd) * 10.0;

	// --- atmosphere ---
	float elev = dot(d, u);
	float horizon = pow(1.0 - clamp(elev, 0.0, 1.0), 3.2);
	float day = clamp(dot(u, s) * 3.0 + 0.25, 0.0, 1.0);
	vec3 air = mix(vec3(0.075, 0.215, 0.520), vec3(0.560, 0.700, 0.920), horizon) * day;
	air += vec3(1.0, 0.82, 0.55) * (pow(sd, 14.0) * 0.55 + pow(sd, 3.0) * 0.09) * day;
	// Fade out just below the horizon so the ground mesh takes over cleanly.
	air *= 0.15 + 0.85 * smoothstep(-0.30, 0.03, elev);

	COLOR = stars * star_col * star_gain * (1.0 - atmo * 0.93) + sun + air * atmo;
}
