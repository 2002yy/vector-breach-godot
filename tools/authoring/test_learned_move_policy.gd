extends SceneTree
const LearnedMovePolicyScript = preload("res://scripts/ai/LearnedMovePolicy.gd")

func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 2:
		push_error("usage: <model.json> <parity.json>")
		quit(1)
		return
	var policy = LearnedMovePolicyScript.new()
	if not policy.load_from_json(args[0]):
		push_error("cannot load model " + args[0])
		quit(1)
		return
	if not FileAccess.file_exists(args[1]):
		push_error("missing parity file " + args[1])
		quit(1)
		return
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(args[1])) as Dictionary
	var cases: Array = data.get("cases", []) as Array
	var max_diff := 0.0
	var top_matches := 0
	var count := 0
	for case_variant in cases:
		var case := case_variant as Dictionary
		var legal: Dictionary = case.get("legal", {}) as Dictionary
		var features: Array = policy.extract_features(legal)
		var probabilities: Array = policy.predict_from_features(features)
		var expected: Array = case.get("expected_probabilities", []) as Array
		if probabilities.size() != expected.size():
			push_error("probability size mismatch")
			quit(1)
			return
		var best := 0
		var expected_best := 0
		for index in range(probabilities.size()):
			var diff := absf(float(probabilities[index]) - float(expected[index]))
			max_diff = maxf(max_diff, diff)
			if float(probabilities[index]) > float(probabilities[best]):
				best = index
			if float(expected[index]) > float(expected[expected_best]):
				expected_best = index
		if best == expected_best:
			top_matches += 1
		count += 1
	print("LEARNED_POLICY_PARITY cases=", count, " max_abs_diff=", snappedf(max_diff, 0.000001), " top_matches=", top_matches)
	# Small GDScript batch inference timing on legal fixture features.
	if not cases.is_empty():
		var rows: Array = []
		for index in range(10):
			var legal: Dictionary = (cases[index % cases.size()] as Dictionary).get("legal", {}) as Dictionary
			rows.append(policy.extract_features(legal))
		for batch_size in [1, 5, 10]:
			var batch_rows: Array = rows.slice(0, batch_size)
			for _warm in range(5):
				policy.predict_batch(batch_rows)
			var samples: Array = []
			for _iteration in range(60):
				var began := Time.get_ticks_usec()
				policy.predict_batch(batch_rows)
				samples.append(float(Time.get_ticks_usec() - began))
			samples.sort()
			var median_us := float(samples[int(float(samples.size() - 1) * 0.5)])
			var p95_us := float(samples[int(float(samples.size() - 1) * 0.95)])
			print("LEARNED_POLICY_TIMING batch=", batch_size, " median_ms=", snappedf(median_us / 1000.0, 0.001), " p95_ms=", snappedf(p95_us / 1000.0, 0.001))
	quit(0 if max_diff < 0.002 and top_matches == count else 1)
