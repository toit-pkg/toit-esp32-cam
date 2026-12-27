// Copyright (C) 2026 Toit contributors. All rights reserved.
// Use of this source code is governed by a Zero-Clause BSD license that can be
// found in the TESTS_LICENSE file.

import dvp
import expect show *
import monitor
import esp32-cam show *

class MockSensor implements Sensor:
  configure-calls/int := 0
  init-calls/int := 0
  power-down-calls/int := 0
  jpeg-quality-calls/int := 0
  last-frame-size/FrameSize? := null
  last-format/int := -1
  last-jpeg-quality/int := -1
  warmup/int := 2
  on-configure/Lambda? := null

  name -> string: return "MOCK"
  i2c-address -> int: return 0x30
  init -> none: init-calls++
  configure --frame-size/FrameSize --format/int --jpeg-quality/int -> none:
    configure-calls++
    if on-configure: on-configure.call
    last-frame-size = frame-size
    last-format = format
    last-jpeg-quality = jpeg-quality
  invert-pclk -> bool: return false
  invert-vsync -> bool: return false
  invert-href -> bool: return false
  packing format/int -> int:
    return format == PIXEL-FORMAT-GRAYSCALE ? dvp.Port.PACKING-EVEN-BYTES : dvp.Port.PACKING-NONE
  warmup-frames -> int: return warmup
  set-jpeg-quality quality/int -> none:
    jpeg-quality-calls++
    last-jpeg-quality = quality
  set-vertical-flip enable/bool -> none:
  set-horizontal-mirror enable/bool -> none:
  set-colorbar enable/bool -> none:
  set-brightness level/int -> none:
  set-contrast level/int -> none:
  set-saturation level/int -> none:
  set-auto-exposure enable/bool -> none:
  set-auto-gain enable/bool -> none:
  set-auto-white-balance enable/bool -> none:
  power-down -> none: power-down-calls++

class MockCapturePort implements CapturePort:
  buffer-size/int := ?
  buffer-count/int := ?
  format/int := ?
  grab-latest/bool := ?

  started/bool := false
  closed/bool := false
  start-calls/int := 0
  configure-calls/int := 0
  configured/bool := true
  stop-calls/int := 0
  read-calls/int := 0
  dropped/int := 0
  // The number of following calls that fail.
  failing-starts/int := 0
  failing-configures/int := 0
  block-reads/bool := false
  read-delay-ms/int := 0
  frame-seq/int := 0

  constructor .buffer-size .buffer-count .format .grab-latest:

  start -> none:
    if closed: throw "CLOSED"
    if not configured: throw "INVALID_STATE"
    start-calls++
    if failing-starts > 0:
      failing-starts--
      throw "START_FAILED"
    started = true

  configure --buffer-size/int --buffer-count/int --format/int --grab-latest/bool -> none:
    if closed: throw "CLOSED"
    if started: throw "INVALID_STATE"
    configure-calls++
    configured = false
    if failing-configures > 0:
      failing-configures--
      throw "MALLOC_FAILED"
    this.buffer-size = buffer-size
    this.buffer-count = buffer-count
    this.format = format
    this.grab-latest = grab-latest
    configured = true

  stop -> none:
    if closed: throw "CLOSED"
    stop-calls++
    started = false

  read-frame [block] -> any:
    if closed: throw "CLOSED"
    if not started: throw "INVALID_STATE"
    read-calls++
    if read-delay-ms > 0:
      sleep --ms=read-delay-ms
    if block-reads:
      sleep --ms=10_000
    seq := ++frame-seq
    bytes := #[0xff, 0xd8, seq & 0xff, 0xff, 0xd9]
    return block.call bytes (seq * 1000)

  dropped-frame-count -> int:
    if closed: throw "CLOSED"
    return dropped

  close -> none:
    closed = true
    started = false

TEST-PINS ::= PinConfig --data=[5, 18, 19, 21, 36, 39, 34, 35] --pclk=22 --vsync=25 --href=23 --siod=26 --sioc=27

main:
  test-frame
  test-camera-validation
  test-capture-warmup-and-timeout
  test-take-picture-and-concurrent-start
  test-set-jpeg-quality-buffer-sizing
  test-reconfigure-and-rollback
  test-start-while-reconfiguring
  test-close-powers-down
  print "camera-test passed."

test-frame -> none:
  payload := #[1, 2, 3, 4]
  frame := Frame payload 320 240 PIXEL-FORMAT-JPEG 123_456
  expect-equals payload frame.bytes
  expect-equals 320 frame.width
  expect-equals 240 frame.height
  expect-equals PIXEL-FORMAT-JPEG frame.format
  expect-equals 123_456 frame.timestamp-us

test-camera-validation -> none:
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --xclk-frequency=0 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --xclk-frequency=-100 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --xclk-frequency=40_000_001 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --format=99 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --jpeg-quality=-1 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --jpeg-quality=64 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --buffer-count=0 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --buffer-count=4 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --buffer-count=1 --grab-latest --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --buffer-size=8 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --frame-size=FRAMESIZE-QVGA --format=PIXEL-FORMAT-RGB565 --buffer-size=1024 --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --frame-size=(FrameSize 322 240 "BAD-ALIGN") --sensor=MockSensor
  expect-throw "INVALID_ARGUMENT":
    Camera --pins=TEST-PINS --frame-size=(FrameSize 800 800 "TOO-WIDE" --aspect-ratio=99)

  // Valid raw buffer-size and 40 MHz XCLK pass validation before hitting host DVP primitive.
  mock-raw := MockSensor
  expect-throw "PRIMITIVE_LOOKUP_FAILED":
    Camera --pins=TEST-PINS --xclk-frequency=40_000_000 --frame-size=FRAMESIZE-QVGA --format=PIXEL-FORMAT-RGB565 --buffer-size=(320 * 240 * 2) --sensor=mock-raw
  expect-equals 1 mock-raw.init-calls

  // Valid arguments pass Toit validation and invoke sensor.init + sensor.configure
  // before hitting host PRIMITIVE_LOOKUP_FAILED on dvp.Port.
  mock := MockSensor
  expect-throw "PRIMITIVE_LOOKUP_FAILED":
    Camera --pins=TEST-PINS --sensor=mock
  expect-equals 1 mock.init-calls
  expect-equals 1 mock.configure-calls

test-capture-warmup-and-timeout -> none:
  sensor := MockSensor
  sensor.warmup = 2
  ports := []
  camera := Camera
      --pins=TEST-PINS
      --frame-size=FRAMESIZE-QVGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=12
      --sensor=sensor
      --port-factory=:: | size count fmt latest |
        p := MockCapturePort size count fmt latest
        ports.add p
        p
  try:
    port := ports.last as MockCapturePort
    port.dropped = 7
    expect-equals 7 camera.dropped-frame-count

    // Capturing before start throws INVALID_STATE.
    expect-throw "INVALID_STATE":
      camera.capture: null

    camera.start
    expect-equals 1 port.start-calls

    // First capture discards 2 warmup frames and delivers frame #3.
    seen-seq := 0
    camera.capture: | frame/Frame |
      expect-equals 320 frame.width
      expect-equals 240 frame.height
      expect-equals PIXEL-FORMAT-JPEG frame.format
      expect-equals 3000 frame.timestamp-us
      seen-seq = frame.bytes[2]
      // Re-entrant capture/take-picture/reconfigure inside capture block must throw INVALID_STATE.
      expect-throw "INVALID_STATE": camera.capture: null
      expect-throw "INVALID_STATE": camera.take-picture
      expect-throw "INVALID_STATE": camera.reconfigure --frame-size=FRAMESIZE-VGA
    expect-equals 3 seen-seq
    expect-equals 3 port.read-calls

    // Second capture skips warmup and delivers frame #4.
    camera.capture: | frame/Frame |
      expect-equals 4 frame.bytes[2]
    expect-equals 4 port.read-calls

    // Capture timeout aborts a stalled port with DEADLINE_EXCEEDED.
    port.block-reads = true
    expect-throw "DEADLINE_EXCEEDED":
      camera.capture --timeout=(Duration --ms=30): null
    port.block-reads = false

    camera.stop
    expect-equals 1 port.stop-calls
  finally:
    camera.close

test-take-picture-and-concurrent-start -> none:
  sensor := MockSensor
  sensor.warmup = 1
  ports := []
  camera := Camera
      --pins=TEST-PINS
      --frame-size=FRAMESIZE-QVGA
      --format=PIXEL-FORMAT-JPEG
      --sensor=sensor
      --port-factory=:: | size count fmt latest |
        p := MockCapturePort size count fmt latest
        ports.add p
        p
  try:
    port := ports.last as MockCapturePort

    // 1. Transient take-picture starts, discards warmup, copies frame, and stops.
    snap := camera.take-picture
    expect-equals #[0xff, 0xd8, 2, 0xff, 0xd9] snap
    expect-equals 1 port.start-calls
    expect-equals 1 port.stop-calls
    expect-not port.started

    // 2. If another task calls camera.start while take-picture is in flight,
    //    take-picture must NOT stop the newly requested stream.
    port.read-delay-ms = 40
    started-latch := monitor.Latch
    task::
      sleep --ms=15
      camera.start
      started-latch.set true
    snap2 := camera.take-picture
    started-latch.get
    expect-equals 5 snap2.size
    expect port.started
    expect-equals 1 port.stop-calls  // Still only 1 stop from test (1)!

    // 3. Subsequent capture succeeds because stream stayed started.
    port.read-delay-ms = 0
    camera.capture: | frame/Frame |
      expect-equals 5 frame.bytes.size
  finally:
    camera.close

test-set-jpeg-quality-buffer-sizing -> none:
  sensor := MockSensor
  ports := []
  camera := Camera
      --pins=TEST-PINS
      --frame-size=FRAMESIZE-VGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=12
      --sensor=sensor
      --port-factory=:: | size count fmt latest |
        p := MockCapturePort size count fmt latest
        ports.add p
        p
  try:
    expect-equals 1 ports.size
    initial-size := (ports.first as MockCapturePort).buffer-size

    // Lowering quality (higher number = smaller frames) updates sensor in-place without reconfiguring the port.
    camera.set-jpeg-quality 20
    expect-equals 0 (ports.first as MockCapturePort).configure-calls
    expect-equals 1 sensor.jpeg-quality-calls
    expect-equals 20 camera.jpeg-quality

    // Raising quality into < 8 triggers reconfigure so the DMA buffer grows to (w*h)/3.
    camera.set-jpeg-quality 4
    expect-equals 1 ports.size
    expect-equals 1 (ports.first as MockCapturePort).configure-calls
    expect-equals 4 camera.jpeg-quality
    expect (ports.last as MockCapturePort).buffer-size > initial-size
  finally:
    camera.close

test-reconfigure-and-rollback -> none:
  sensor := MockSensor
  ports := []
  camera := Camera
      --pins=TEST-PINS
      --frame-size=FRAMESIZE-QVGA
      --format=PIXEL-FORMAT-JPEG
      --jpeg-quality=12
      --buffer-count=2
      --sensor=sensor
      --port-factory=:: | size count fmt latest |
        p := MockCapturePort size count fmt latest
        ports.add p
        p
  try:
    port := ports.first as MockCapturePort
    expect port.grab-latest
    camera.start
    expect-equals FRAMESIZE-QVGA camera.frame-size
    expect-equals PIXEL-FORMAT-JPEG camera.format

    // Successful reconfigure updates settings and restarts the stream.
    camera.reconfigure --frame-size=FRAMESIZE-VGA --format=PIXEL-FORMAT-RGB565 --buffer-count=1
    expect-equals FRAMESIZE-VGA camera.frame-size
    expect-equals PIXEL-FORMAT-RGB565 camera.format
    expect port.started
    expect-equals PIXEL-FORMAT-RGB565 port.format
    expect-equals (640 * 480 * 2) port.buffer-size
    // A single buffer can't hold an older and a newer frame.
    expect-not port.grab-latest

    check-unchanged := :
      expect-equals FRAMESIZE-VGA camera.frame-size
      expect-equals PIXEL-FORMAT-RGB565 camera.format
      expect-equals FRAMESIZE-VGA sensor.last-frame-size
      expect-equals PIXEL-FORMAT-RGB565 sensor.last-format
      expect port.started
      expect-equals (640 * 480 * 2) port.buffer-size
      expect-equals 1 port.buffer-count
      expect-not port.grab-latest

    // A failed start must go back to the previous settings.
    port.failing-starts = 1
    expect-throw "START_FAILED":
      camera.reconfigure --frame-size=FRAMESIZE-SVGA --format=PIXEL-FORMAT-JPEG --jpeg-quality=6 --buffer-count=3
    check-unchanged.call

    // The same if there isn't enough memory.
    port.failing-configures = 1
    expect-throw "MALLOC_FAILED":
      camera.reconfigure --frame-size=FRAMESIZE-SVGA --buffer-count=3
    check-unchanged.call

    // The previous buffers can't be allocated either: the camera is stopped.
    port.failing-configures = 2
    expect-throw "MALLOC_FAILED":
      camera.reconfigure --frame-size=FRAMESIZE-SVGA --buffer-count=3
    expect-not port.started
    expect-throw "INVALID_STATE": camera.start
    expect-throw "INVALID_STATE": camera.capture: null
    // A smaller frame size helps.
    camera.reconfigure --frame-size=FRAMESIZE-QQVGA
    camera.start
    camera.capture: | frame/Frame | expect-equals 160 frame.width

    // With several buffers, the latest frame is used again.
    camera.reconfigure --buffer-count=2
    expect port.grab-latest
    camera.reconfigure --buffer-count=2 --no-grab-latest
    expect-not port.grab-latest
    camera.reconfigure --buffer-count=3
    expect-not port.grab-latest

    // The port was never closed.
    expect-equals 1 ports.size
    expect-not port.closed
  finally:
    camera.close

test-start-while-reconfiguring -> none:
  sensor := MockSensor
  ports := []
  camera := Camera
      --pins=TEST-PINS
      --sensor=sensor
      --port-factory=:: | size count fmt latest |
        p := MockCapturePort size count fmt latest
        ports.add p
        p
  try:
    // Another task must not start the port with half of the settings.
    start-error := null
    sensor.on-configure = ::
      sensor.on-configure = null
      done := monitor.Latch
      task:: done.set (catch: camera.start)
      start-error = done.get
    camera.reconfigure --frame-size=FRAMESIZE-QVGA
    expect-equals "INVALID_STATE" start-error
    camera.start
    camera.stop

    // Closing while the sensor is configured.
    sensor.on-configure = ::
      sensor.on-configure = null
      camera.close
    expect-throw "CLOSED": camera.reconfigure --frame-size=FRAMESIZE-VGA
    expect (ports.first as MockCapturePort).closed
  finally:
    camera.close

test-close-powers-down -> none:
  sensor := MockSensor
  ports := []
  camera := Camera
      --pins=TEST-PINS
      --sensor=sensor
      --port-factory=:: | size count fmt latest |
        p := MockCapturePort size count fmt latest
        ports.add p
        p
  camera.close
  expect-equals 1 sensor.power-down-calls
  expect (ports.first as MockCapturePort).closed
  // Idempotent second close.
  camera.close
  expect-equals 1 sensor.power-down-calls
  // Post-close operations throw CLOSED.
  expect-throw "CLOSED": camera.start
  expect-throw "CLOSED": camera.stop
  expect-throw "CLOSED": camera.capture: null
  expect-throw "CLOSED": camera.take-picture
  expect-throw "CLOSED": camera.set-jpeg-quality 10
  expect-throw "CLOSED": camera.sensor
