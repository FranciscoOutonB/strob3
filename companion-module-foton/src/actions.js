// Companion actions: each sends one OSC message to Foton.

const executorOption = {
	id: 'exec',
	type: 'number',
	label: 'Executor (0 = el seleccionado en Foton)',
	default: 0,
	min: 0,
	max: 64,
}

const featureChoices = [
	{ id: 1, label: '1 Dimmer' },
	{ id: 2, label: '2 Posición' },
	{ id: 3, label: '3 Gobo' },
	{ id: 4, label: '4 Color' },
	{ id: 5, label: '5 Haz' },
	{ id: 6, label: '6 Control' },
]

const switchChoices = [
	{ id: 'toggle', label: 'Alternar' },
	{ id: 'on', label: 'Encender' },
	{ id: 'off', label: 'Apagar' },
]

const holdOption = {
	id: 'state',
	type: 'dropdown',
	label: 'Estado',
	default: 'on',
	choices: [
		{ id: 'on', label: 'Encender (al pulsar)' },
		{ id: 'off', label: 'Apagar (al soltar)' },
	],
}

const divisionOption = {
	id: 'division',
	type: 'dropdown',
	label: 'Figura',
	default: 16,
	choices: [
		{ id: 0, label: 'Apagado' },
		{ id: 4, label: '1/4' },
		{ id: 8, label: '1/8' },
		{ id: 16, label: '1/16' },
		{ id: 32, label: '1/32' },
	],
}

/** @param {import('./main.js').default} self */
export function updateActions(self) {
	const exec = (verb) => async (event) => {
		const n = Number(event.options.exec) || 0
		self.sendOSC(n > 0 ? `/foton/exec/${n}/${verb}` : `/foton/${verb}`)
	}
	const onOff = (path) => async (event) => {
		const mode = event.options.mode
		self.sendOSC(path, mode === 'toggle' ? [] : [{ type: 'i', value: mode === 'on' ? 1 : 0 }])
	}

	self.setActionDefinitions({
		go: { name: 'GO', options: [executorOption], callback: exec('go') },
		back: { name: 'Atrás', options: [executorOption], callback: exec('back') },
		off: { name: 'Off (soltar lista)', options: [executorOption], callback: exec('off') },
		goto: {
			name: 'Ir a cue',
			options: [
				{ id: 'cue', type: 'number', label: 'Número de cue (admite decimales)', default: 1, min: 0, max: 100000, step: 0.1 },
				{ ...executorOption, label: 'Lista (0 = la seleccionada)' },
			],
			callback: async (event) => {
				const args = [{ type: 'f', value: Number(event.options.cue) }]
				const n = Number(event.options.exec) || 0
				if (n > 0) args.push({ type: 'i', value: n })
				self.sendOSC('/foton/goto', args)
			},
		},
		exec_level: {
			name: 'Nivel de executor',
			options: [
				{ ...executorOption, min: 1, default: 1, label: 'Executor' },
				{ id: 'level', type: 'number', label: 'Nivel (%)', default: 100, min: 0, max: 100 },
			],
			callback: async (event) => {
				self.sendOSC(`/foton/exec/${Number(event.options.exec) || 1}/level`, [
					{ type: 'f', value: Number(event.options.level) / 100 },
				])
			},
		},
		clear: { name: 'Clear programmer', options: [], callback: async () => self.sendOSC('/foton/clear') },
		tap: { name: 'Tap tempo', options: [], callback: async () => self.sendOSC('/foton/tap') },
		bpm: {
			name: 'Fijar BPM',
			options: [{ id: 'bpm', type: 'number', label: 'BPM', default: 120, min: 20, max: 300 }],
			callback: async (event) => self.sendOSC('/foton/bpm', [{ type: 'f', value: Number(event.options.bpm) }]),
		},
		master: {
			name: 'Grand master',
			options: [{ id: 'level', type: 'number', label: 'Nivel (%)', default: 100, min: 0, max: 100 }],
			callback: async (event) =>
				self.sendOSC('/foton/master', [{ type: 'f', value: Number(event.options.level) / 100 }]),
		},
		blackout: {
			name: 'Blackout',
			options: [{ id: 'mode', type: 'dropdown', label: 'Modo', default: 'toggle', choices: switchChoices }],
			callback: onOff('/foton/blackout'),
		},
		highlight: {
			name: 'Highlight',
			options: [{ id: 'mode', type: 'dropdown', label: 'Modo', default: 'toggle', choices: switchChoices }],
			callback: onOff('/foton/highlight'),
		},
		preset: {
			name: 'Aplicar preset a la selección',
			options: [
				{ id: 'feature', type: 'dropdown', label: 'Tipo', default: 4, choices: featureChoices },
				{ id: 'number', type: 'number', label: 'Número', default: 1, min: 1, max: 999 },
			],
			callback: async (event) =>
				self.sendOSC(`/foton/preset/${Number(event.options.feature)}/${Number(event.options.number)}`),
		},
		group: {
			name: 'Seleccionar grupo',
			options: [{ id: 'number', type: 'number', label: 'Grupo', default: 1, min: 1, max: 999 }],
			callback: async (event) => self.sendOSC(`/foton/group/${Number(event.options.number)}`),
		},
		exec_flash: {
			name: 'Flash de executor (pon «Encender» al pulsar y «Apagar» al soltar)',
			options: [{ ...executorOption, min: 1, default: 1, label: 'Executor' }, holdOption],
			callback: async (event) =>
				self.sendOSC(`/foton/exec/${Number(event.options.exec)}/flash`, [{ type: 'i', value: event.options.state === 'on' ? 1 : 0 }]),
		},
		exec_swap: {
			name: 'Swap de executor (solo este mientras se mantiene)',
			options: [{ ...executorOption, min: 1, default: 1, label: 'Executor' }, holdOption],
			callback: async (event) =>
				self.sendOSC(`/foton/exec/${Number(event.options.exec)}/swap`, [{ type: 'i', value: event.options.state === 'on' ? 1 : 0 }]),
		},
		strobe: {
			name: 'Strobe en tempo',
			options: [divisionOption],
			callback: async (event) => self.sendOSC('/foton/strobe', [{ type: 'i', value: Number(event.options.division) }]),
		},
		chase: {
			name: 'Chase de dimmer en tempo',
			options: [divisionOption],
			callback: async (event) => self.sendOSC('/foton/chase', [{ type: 'i', value: Number(event.options.division) }]),
		},
		blinder: {
			name: 'Blinder',
			options: [{ id: 'mode', type: 'dropdown', label: 'Modo', default: 'on', choices: switchChoices }],
			callback: onOff('/foton/blinder'),
		},
		fx_off: { name: 'Apagar FX (strobe, chase, blinder)', options: [], callback: async () => self.sendOSC('/foton/fxoff', [{ type: 'i', value: 1 }]) },
		command: {
			name: 'Comando (línea de comandos)',
			options: [{ id: 'text', type: 'textinput', label: 'Comando', default: '1 thru 4 at 50' }],
			callback: async (event) => self.sendOSC('/foton/cmd', [{ type: 's', value: String(event.options.text) }]),
		},
	})
}
