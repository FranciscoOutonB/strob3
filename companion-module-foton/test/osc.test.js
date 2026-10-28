import { test } from 'node:test'
import assert from 'node:assert/strict'
import { encode, decode } from '../src/osc.js'
import { emptyState, applyStateMessage, variableValues } from '../src/state.js'

test('OSC round trip', () => {
	const bytes = encode('/foton/exec/2/level', [
		{ type: 'f', value: 0.5 },
		{ type: 'i', value: 3 },
		{ type: 's', value: 'hola' },
		{ type: 'T' },
	])
	assert.equal(bytes.length % 4, 0)
	assert.deepEqual(decode(bytes), [{ address: '/foton/exec/2/level', args: [0.5, 3, 'hola', true] }])
})

test('bundles are flattened', () => {
	const inner = encode('/foton/state/bpm', [{ type: 'f', value: 128 }])
	const size = Buffer.alloc(4)
	size.writeUInt32BE(inner.length)
	const bundle = Buffer.concat([Buffer.from('#bundle\0', 'latin1'), Buffer.alloc(8), size, inner])
	assert.deepEqual(decode(bundle), [{ address: '/foton/state/bpm', args: [128] }])
})

test('state messages update variables', () => {
	const s = emptyState()
	assert.equal(applyStateMessage(s, '/foton/state/bpm', [124.5]), true)
	assert.equal(applyStateMessage(s, '/foton/state/bpm', [124.5]), false)
	applyStateMessage(s, '/foton/state/exec/1/cue', ['2.5'])
	applyStateMessage(s, '/foton/state/exec/1/active', [1])
	applyStateMessage(s, '/foton/state/blackout', [1])
	applyStateMessage(s, '/foton/state/timecode', ['01:00:12:05'])
	const v = variableValues(s)
	assert.equal(v.bpm, 124.5)
	assert.equal(v.exec_1_cue, '2.5')
	assert.equal(v.exec_1_active, 'ON')
	assert.equal(v.blackout, 'ON')
	assert.equal(v.timecode, '01:00:12:05')
	assert.equal(applyStateMessage(s, '/otra/cosa', [1]), false)
})
