shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix, shadows_disabled;

uniform float grid_size = 1.0;
uniform float line_width = 1.0;
uniform float major_every = 10.0;
uniform vec3 fade_center = vec3(0.0);
uniform float fade_radius = 50.0;
uniform vec4 axis_u_color : source_color = vec4(0.9, 0.25, 0.3, 1.0);
uniform vec4 axis_v_color : source_color = vec4(0.25, 0.45, 0.95, 1.0);

varying vec2 gp;
varying vec3 wpos;

void vertex() {
	gp = VERTEX.xz;
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

float lines(vec2 c) {
	vec2 d = max(fwidth(c), vec2(1e-6));
	vec2 g = abs(fract(c - 0.5) - 0.5) / d;
	float l = 1.0 - min(min(g.x, g.y) / line_width, 1.0);
	// fade out when cells become smaller than a few pixels
	return l * (1.0 - smoothstep(0.12, 0.4, max(d.x, d.y) * line_width));
}

void fragment() {
	vec2 c = gp / grid_size;
	float minor = lines(c);
	float major = lines(c / major_every);
	vec2 dp = max(fwidth(gp), vec2(1e-6));
	float au = 1.0 - min(abs(gp.y) / (dp.y * 1.5 * line_width), 1.0);
	float av = 1.0 - min(abs(gp.x) / (dp.x * 1.5 * line_width), 1.0);

	vec3 col = vec3(0.62, 0.48, 0.70);  // purple-tinted lines on #15001c
	float a = max(minor * 0.22, major * 0.45);
	col = mix(col, axis_u_color.rgb, au);
	a = max(a, au * 0.9);
	col = mix(col, axis_v_color.rgb, av);
	a = max(a, av * 0.9);

	float dist = length(wpos - fade_center);
	ALBEDO = col;
	ALPHA = a * (1.0 - smoothstep(fade_radius * 0.4, fade_radius, dist));
}
