// Companion feedbacks driven by the state Foton reports.
import { combineRgb } from '@companion-module/base'

/** @param {import('./main.js').default} self */
export function updateFeedbacks(self) {
	const on = { bgcolor: combineRgb(220, 40, 40), color: combineRgb(255, 255, 255) }
	const green = { bgcolor: combineRgb(30, 160, 60), color: combineRgb(255, 255, 255) }
	const amber = { bgcolor: combineRgb(230, 150, 20), color: combineRgb(0, 0, 0) }
	const execOption = { id: 'exec', type: 'number', label: 'Executor', default: 1, min: 1, max: 64 }

	self.setFeedbackDefinitions({
		blackout: {
			name: 'Blackout activo',
			type: 'boolean',
			defaultStyle: on,
			options: [],
			callback: () => self.state.blackout,
		},
		highlight: {
			name: 'Highlight activo',
			type: 'boolean',
			defaultStyle: amber,
			options: [],
			callback: () => self.state.highlight,
		},
		strobe: {
			name: 'Strobe activo',
			type: 'boolean',
			defaultStyle: { bgcolor: combineRgb(240, 240, 240), color: combineRgb(0, 0, 0) },
			options: [],
			callback: () => self.state.strobe > 0,
		},
		chase: {
			name: 'Chase activo',
			type: 'boolean',
			defaultStyle: amber,
			options: [],
			callback: () => self.state.chase > 0,
		},
		blinder: {
			name: 'Blinder activo',
			type: 'boolean',
			defaultStyle: { bgcolor: combineRgb(250, 210, 40), color: combineRgb(0, 0, 0) },
			options: [],
			callback: () => self.state.blinder,
		},
		programmer: {
			name: 'Programmer con valores',
			type: 'boolean',
			defaultStyle: amber,
			options: [],
			callback: () => self.state.programmer > 0,
		},
		exec_active: {
			name: 'Executor reproduciendo',
			type: 'boolean',
			defaultStyle: green,
			options: [execOption],
			callback: (feedback) => self.state.executors[Number(feedback.options.exec)]?.active === true,
		},
		exec_on_cue: {
			name: 'Executor en una cue',
			type: 'boolean',
			defaultStyle: green,
			options: [execOption, { id: 'cue', type: 'textinput', label: 'Número de cue', default: '1' }],
			callback: (feedback) =>
				self.state.executors[Number(feedback.options.exec)]?.cue === String(feedback.options.cue).trim(),
		},
		selected_list: {
			name: 'Lista seleccionada en Foton',
			type: 'boolean',
			defaultStyle: { bgcolor: combineRgb(40, 90, 200), color: combineRgb(255, 255, 255) },
			options: [execOption],
			callback: (feedback) => self.state.list === Number(feedback.options.exec),
		},
	})
}
