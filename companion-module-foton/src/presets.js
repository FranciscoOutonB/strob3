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

	// Hold buttons: on while pressed, off on release.
	const hold = (name, text, actionId, down, up, feedbackId, bgcolor) => ({
		type: 'simple',
		name,
		style: { text, size: 'auto', color: white, bgcolor: dark },
		steps: [{ down: [{ actionId, options: down }], up: [{ actionId, options: up }] }],
		feedbacks: feedbackId ? [{ feedbackId, options: {}, style: { bgcolor, color: black } }] : [],
	})
	presets.fx_strobe = hold('Strobe 1/16 (mantener)', 'STROBE', 'strobe', { division: 16 }, { division: 0 }, 'strobe', white)
	presets.fx_blinder = hold('Blinder (mantener)', 'BLINDER', 'blinder', { mode: 'on' }, { mode: 'off' }, 'blinder', combineRgb(250, 210, 40))
	presets.fx_chase = hold('Chase 1/8 (mantener)', 'CHASE', 'chase', { division: 8 }, { division: 0 }, 'chase', combineRgb(230, 150, 20))
	presets.fx_off = button('Apagar FX', 'FX\\nOFF', 'fx_off')
	const fx = ['fx_strobe', 'fx_blinder', 'fx_chase', 'fx_off']
	for (let n = 1; n <= 8; n++) {
		const id = `exec_${n}_flash`
		presets[id] = hold(`Executor ${n} flash`, `FLASH\\n$(${label}:exec_${n}_name)`, 'exec_flash',
			{ exec: n, state: 'on' }, { exec: n, state: 'off' }, null)
		fx.push(id)
	}

	self.setPresetDefinitions(
		[
			{ id: 'playback', name: 'Reproducción', definitions: playback },
			{ id: 'executors', name: 'Executors', definitions: executors },
			{ id: 'presets', name: 'Presets de color', definitions: presetButtons },
			{ id: 'fx', name: 'FX en vivo y flash', definitions: fx },
		],
		presets,
	)
}
