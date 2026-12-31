package training

// The hold styles a session can rotate through.
Style :: enum {
	Half_Crimp,
	Full_Crimp,
	Open_Hand,
	Three_Finger_Drag,
	Front_Two,
	Middle_Two,
	Back_Two,
	Pinch,
	Sloper,
}

Grip :: struct {
	style:          Style,
	// Edge depth in millimetres (block width for a pinch). 0 means "not measured".
	edge_mm:        int,
	// The most you can hold on this grip, with one hand and with both. They are
	// kept apart because one is about half the other. On a hangboard your own
	// weight counts too. 0 means "unknown, go by feel".
	max_one_kg:     f64,
	max_both_kg:    f64,
	// The weight you attach when training with weights, kept apart the same way.
	// 0 means "not set yet".
	weight_one_kg:  f64,
	weight_both_kg: f64,
	enabled:        bool,
	// The one picked for heavy hangs and max tests.
	strong:         bool,

	// Only read, from data saved before the two were kept apart.
	max_kg:         f64,
}

EDGE_MM_MAX :: 120
MAX_KG_MAX  :: 250
MAX_GRIPS   :: 12

@(rodata)
style_names := [Style]string {
	.Half_Crimp        = "Half crimp",
	.Full_Crimp        = "Full crimp",
	.Open_Hand         = "Open hand",
	.Three_Finger_Drag = "Three-finger drag",
	.Front_Two         = "Front two",
	.Middle_Two        = "Middle two",
	.Back_Two          = "Back two",
	.Pinch             = "Pinch",
	.Sloper            = "Sloper",
}

Finger :: enum {
	Index,
	Middle,
	Ring,
	Little,
}

Fingers :: bit_set[Finger]

@(rodata)
style_fingers := [Style]Fingers {
	.Half_Crimp        = {.Index, .Middle, .Ring, .Little},
	.Full_Crimp        = {.Index, .Middle, .Ring, .Little},
	.Open_Hand         = {.Index, .Middle, .Ring, .Little},
	.Three_Finger_Drag = {.Index, .Middle, .Ring},
	.Front_Two         = {.Index, .Middle},
	.Middle_Two        = {.Middle, .Ring},
	.Back_Two          = {.Ring, .Little},
	.Pinch             = {.Index, .Middle, .Ring, .Little},
	.Sloper            = {.Index, .Middle, .Ring, .Little},
}

default_grips :: proc(allocator := context.allocator) -> [dynamic]Grip {
	grips := make([dynamic]Grip, allocator)
	append(&grips, Grip{style = .Half_Crimp, edge_mm = 17, enabled = true})
	append(&grips, Grip{style = .Full_Crimp, edge_mm = 17, enabled = true})
	append(&grips, Grip{style = .Middle_Two, edge_mm = 25, enabled = true})
	return grips
}

// Moves one grip to another place in the rotation. The grip for heavy hangs can
// depend on the order; it stays the same one.
move_grip :: proc(grips: []Grip, from, to: int) {
	strong, ok := strong_grip(grips)
	step := 1 if to > from else -1
	for i := from; i != to; i += step {
		grips[i], grips[i + step] = grips[i + step], grips[i]
	}
	strong = place_after_move(strong, from, to)
	if now, _ := strong_grip(grips); ok && now != strong {
		pick_strong_grip(grips, strong)
	}
}

// Where the entry at a place ends up when another one, or itself, is moved.
place_after_move :: proc(place, from, to: int) -> int {
	switch {
	case place == from:
		return to
	case place > from && place <= to:
		return place - 1
	case place < from && place >= to:
		return place + 1
	}
	return place
}

// Load to put on a grip, in kg. ok is false when the maximum is unknown.
target_kg :: proc(grip: Grip, hands: Hands, load_percent: int) -> (kg: f64, ok: bool) {
	limit := max_kg(grip, hands)
	if limit <= 0 {
		return 0, false
	}
	return limit * f64(load_percent) / 100, true
}

weight_kg :: proc(grip: Grip, hands: Hands) -> f64 {
	return grip.weight_both_kg if hands == .Both else grip.weight_one_kg
}

set_weight_kg :: proc(grip: ^Grip, hands: Hands, kg: f64) {
	if hands == .Both {
		grip.weight_both_kg = kg
	} else {
		grip.weight_one_kg = kg
	}
}

max_kg :: proc(grip: Grip, hands: Hands) -> f64 {
	return grip.max_both_kg if hands == .Both else grip.max_one_kg
}

set_max_kg :: proc(grip: ^Grip, hands: Hands, kg: f64) {
	if hands == .Both {
		grip.max_both_kg = kg
	} else {
		grip.max_one_kg = kg
	}
}
