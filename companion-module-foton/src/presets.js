// Ready-made Stream Deck buttons.
import { combineRgb } from '@companion-module/base'

const white = combineRgb(255, 255, 255)
const black = combineRgb(0, 0, 0)
const dark = combineRgb(30, 30, 30)

function button(name, text, actionId, options = {}, feedbacks = [], bgcolor = dark) {
	return {
		type: 'simple',
		name,
		style: { text, size: 'auto', color: white, bgcolor },
		steps: [{ down: [{ actionId, options }], up: [] }],
		feedbacks,
	}
}

/** @param {import('./main.js').default} self */
export function updatePresets(self) {
	const label = self.label
	const presets = {
		go: button('GO', 'GO', 'go', { exec: 0 }, [], combineRgb(20, 130, 50)),
		back: button('Atrás', '◀◀', 'back', { exec: 0 }),
		off: button('Off', 'OFF', 'off', { exec: 0 }),
		clear: button('Clear', 'CLEAR\\n$(' + label + ':programmer)', 'clear', {}, [
			{ feedbackId: 'programmer', options: {}, style: { bgcolor: combineRgb(230, 150, 20), color: black } },
		]),
		tap: button('Tap tempo', 'TAP\\n$(' + label + ':bpm)', 'tap'),
		blackout: button('Blackout', 'BLACK\\nOUT', 'blackout', { mode: 'toggle' }, [
			{ feedbackId: 'blackout', options: {}, style: { bgcolor: combineRgb(220, 40, 40), color: white } },
		]),
		highlight: button('Highlight', 'HIGH\\nLIGHT', 'highlight', { mode: 'toggle' }, [
			{ feedbackId: 'highlight', options: {}, style: { bgcolor: combineRgb(230, 150, 20), color: black } },
		]),
	}
	const playback = ['go', 'back', 'off', 'clear', 'tap', 'blackout', 'highlight']

	const executors = []
	for (let n = 1; n <= 8; n++) {
		const id = `exec_${n}_go`
		presets[id] = button(
			`Executor ${n} GO`,
			`$(${label}:exec_${n}_name)\\n$(${label}:exec_${n}_cue)`,
			'go',
			{ exec: n },
			[{ feedbackId: 'exec_active', options: { exec: n }, style: { bgcolor: combineRgb(30, 160, 60), color: white } }],
		)
		executors.push(id)
	}

	const colors = [
		['Rojo', 4, 1, combineRgb(200, 20, 20)],
		['Azul', 4, 2, combineRgb(20, 60, 200)],
		['Color 3', 4, 3, combineRgb(20, 160, 160)],
		['Color 4', 4, 4, combineRgb(160, 40, 160)],
	]
	const presetButtons = []
	for (const [name, feature, number, color] of colors) {
		const id = `preset_${feature}_${number}`
		presets[id] = button(`Preset ${feature}.${number}`, `P ${feature}.${number}\\n${name}`, 'preset', { feature, number }, [], color)
		presetButtons.push(id)
	}

	self.setPresetDefinitions(
		[
			{ id: 'playback', name: 'Reproducción', definitions: playback },
			{ id: 'executors', name: 'Executors', definitions: executors },
			{ id: 'presets', name: 'Presets de color', definitions: presetButtons },
		],
		presets,
	)
}
