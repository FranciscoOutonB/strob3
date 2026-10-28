// Bitfocus Companion module for Foton. Commands go out as OSC; Foton answers every client with
// /foton/state/... messages, which drive feedbacks and variables.
import dgram from 'node:dgram'
import { InstanceBase, InstanceStatus, Regex } from '@companion-module/base'
import { encode, decode } from './osc.js'
import { emptyState, applyStateMessage, variableValues, variableDefinitions } from './state.js'
import { updateActions } from './actions.js'
import { updateFeedbacks } from './feedbacks.js'
import { updatePresets } from './presets.js'
import { UpgradeScripts } from './upgrades.js'

const KEEPALIVE_MS = 10_000
const TIMEOUT_MS = 25_000

export default class FotonInstance extends InstanceBase {
	constructor(internal) {
		super(internal)
		this.state = emptyState()
		this.socket = null
		this.keepalive = null
		this.lastReply = 0
		this.definedExecutors = 0
	}

	async init(config) {
		this.config = config
		updateActions(this)
		updateFeedbacks(this)
		updatePresets(this)
		this.defineVariables(4)
		this.connect()
	}

	async destroy() {
		this.disconnect()
	}

	async configUpdated(config) {
		this.config = config
		this.disconnect()
		this.state = emptyState()
		this.connect()
	}

	getConfigFields() {
		return [
			{
				type: 'static-text',
				id: 'info',
				width: 12,
				label: 'Foton',
				value: 'Activa «Recibir OSC» en Foton (Control remoto) y escribe aquí la IP del Mac y el puerto.',
			},
			{ type: 'textinput', id: 'host', label: 'IP de Foton', width: 8, default: '127.0.0.1', regex: Regex.IP },
			{ type: 'textinput', id: 'port', label: 'Puerto OSC', width: 4, default: '8000', regex: Regex.PORT },
		]
	}

	connect() {
		const host = this.config?.host
		const port = Number(this.config?.port)
		if (!host || !port) {
			this.updateStatus(InstanceStatus.BadConfig, 'Falta IP o puerto')
			return
		}
		this.updateStatus(InstanceStatus.Connecting)
		const socket = dgram.createSocket('udp4')
		socket.on('error', (error) => {
			this.log('error', `OSC: ${error.message}`)
			this.updateStatus(InstanceStatus.ConnectionFailure, error.message)
		})
		socket.on('message', (data) => this.received(data))
		// Bind to any free port: Foton replies to the address the commands come from.
		socket.bind(0, () => {
			this.sendOSC('/foton/subscribe')
			this.keepalive = setInterval(() => {
				this.sendOSC('/foton/subscribe')
				if (Date.now() - this.lastReply > TIMEOUT_MS) {
					this.updateStatus(InstanceStatus.Disconnected, 'Foton no responde (¿OSC activado?)')
				}
			}, KEEPALIVE_MS)
		})
		this.socket = socket
	}

	disconnect() {
		clearInterval(this.keepalive)
		this.keepalive = null
		try {
			this.socket?.close()
		} catch {
			// already closed
		}
		this.socket = null
	}

	sendOSC(address, args = []) {
		if (!this.socket) return
		const host = this.config.host
		const port = Number(this.config.port)
		this.socket.send(encode(address, args), port, host, (error) => {
			if (error) this.log('warn', `No se pudo enviar ${address}: ${error.message}`)
		})
	}

	received(data) {
		const messages = decode(data)
		if (messages.length === 0) return
		if (Date.now() - this.lastReply > TIMEOUT_MS || this.lastReply === 0) this.updateStatus(InstanceStatus.Ok)
		this.lastReply = Date.now()
		let changed = false
		for (const m of messages) changed = applyStateMessage(this.state, m.address, m.args) || changed
		if (!changed) return
		if (this.state.execs > this.definedExecutors) this.defineVariables(this.state.execs)
		this.setVariableValues(variableValues(this.state))
		this.checkAllFeedbacks()
	}

	defineVariables(count) {
		this.definedExecutors = Math.max(count, this.definedExecutors)
		this.setVariableDefinitions(variableDefinitions(this.definedExecutors))
	}
}

export { UpgradeScripts }
