// Foton state as reported over OSC (/foton/state/...), turned into Companion variables.

export function emptyState() {
	return {
		show: '',
		timecode: '',
		bpm: 0,
		master: 1,
		blackout: false,
		highlight: false,
		strobe: 0,
		chase: 0,
		blinder: false,
		programmer: 0,
		list: 1,
		execs: 0,
		executors: {},
	}
}

/** Applies one /foton/state message. Returns true if something changed. */
export function applyStateMessage(state, address, args) {
	const parts = address.split('/').filter(Boolean)
	if (parts[0] !== 'foton' || parts[1] !== 'state') return false
	const value = args[0]
	const key = parts[2]
	if (key === 'exec' && parts.length >= 5) {
		const n = Number(parts[3])
		const field = parts[4]
		const exec = (state.executors[n] ??= { name: '', cue: '', cuename: '', level: 1, active: false })
		const next = field === 'active' ? Number(value) !== 0 : field === 'level' ? Number(value) : String(value ?? '')
		if (!(field in exec) || exec[field] === next) return false
		exec[field] = next
		return true
	}
	let next
	switch (key) {
		case 'show':
		case 'timecode':
			next = String(value ?? '')
			break
		case 'bpm':
		case 'master':
			next = Number(value)
			break
		case 'programmer':
		case 'strobe':
		case 'chase':
		case 'list':
		case 'execs':
			next = Math.round(Number(value))
			break
		case 'blackout':
		case 'highlight':
		case 'blinder':
			next = Number(value) !== 0
			break
		default:
			return false
	}
	if (state[key] === next) return false
	state[key] = next
	return true
}

export function variableValues(state) {
	const values = {
		show: state.show,
		timecode: state.timecode,
		bpm: state.bpm ? Math.round(state.bpm * 10) / 10 : '',
		master: Math.round(state.master * 100),
		blackout: state.blackout ? 'ON' : 'OFF',
		highlight: state.highlight ? 'ON' : 'OFF',
		strobe: state.strobe ? `1/${state.strobe}` : 'OFF',
		chase: state.chase ? `1/${state.chase}` : 'OFF',
		blinder: state.blinder ? 'ON' : 'OFF',
		programmer: state.programmer,
		selected_list: state.list,
		executors: state.execs,
	}
	for (const [n, exec] of Object.entries(state.executors)) {
		values[`exec_${n}_name`] = exec.name
		values[`exec_${n}_cue`] = exec.cue
		values[`exec_${n}_cuename`] = exec.cuename
		values[`exec_${n}_level`] = Math.round(exec.level * 100)
		values[`exec_${n}_active`] = exec.active ? 'ON' : 'OFF'
	}
	return values
}

export function variableDefinitions(executorCount) {
	const defs = {
		show: { name: 'Nombre del show' },
		timecode: { name: 'Timecode del motor de tiempo (Pro DJ Link)' },
		bpm: { name: 'Tempo (BPM)' },
		master: { name: 'Grand master (%)' },
		blackout: { name: 'Blackout (ON/OFF)' },
		highlight: { name: 'Highlight (ON/OFF)' },
		strobe: { name: 'Strobe (1/16, OFF…)' },
		chase: { name: 'Chase (1/8, OFF…)' },
		blinder: { name: 'Blinder (ON/OFF)' },
		programmer: { name: 'Luminarias en el programmer' },
		selected_list: { name: 'Lista seleccionada (número)' },
		executors: { name: 'Cantidad de executors' },
	}
	for (let n = 1; n <= executorCount; n++) {
		defs[`exec_${n}_name`] = { name: `Executor ${n}: nombre de la lista` }
		defs[`exec_${n}_cue`] = { name: `Executor ${n}: número de cue` }
		defs[`exec_${n}_cuename`] = { name: `Executor ${n}: nombre de cue` }
		defs[`exec_${n}_level`] = { name: `Executor ${n}: nivel (%)` }
		defs[`exec_${n}_active`] = { name: `Executor ${n}: activo (ON/OFF)` }
	}
	return defs
}
