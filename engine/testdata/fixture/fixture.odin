package fixture

@(export)
synth_descriptors :: proc "c" (count: ^int) -> rawptr {
	count^ = 1
	return nil
}
