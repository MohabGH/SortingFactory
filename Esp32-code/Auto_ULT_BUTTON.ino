// Libraries

#include <Wire.h>    // I2C To connect PCA9685 To ESP32-S
#include <Adafruit_PWMServoDriver.h>  // To control Servo Motor through PCA9685
#include <BluetoothSerial.h> // To turn on Bluetooth Classic (SPP) in ESP32-S so it can communicate serially with the Mobile App
#include <math.h> // AUTO-S2: Math library for sqrt(), atan2(), acos(), sin(), cos(), round()
#include <Preferences.h> // BIN-MON: Built-in ESP32 library to save bin counters permanently in Non-Volatile Flash Memory (NVS)

// System Constants 

// Constants for PCA9685 to Control Servos

#define NUM_SERVO 6 // Number of used servo motors from 0 to 5 in PCA9685
#define SERVO_MIN_TICK 120 // assumed number of cycles to get "0" angle for servo motor
#define SERVO_MAX_TICK 510 // assumed number of cycles to get "180" angle for servo motor
#define SERVO_FREQ 50  // Standard Servo motor working frequency equivalent for a single pulse each 20ms
#define PCA9685_ADDR 0x40 // Default I2C address of the PCA9685 servo driver board

// Constants for Bluetooth Classic

#define BT_DEVICE_NAME "SFRA_ESP"  // The name that will appear on the mobile while scanning for nearby Bluetooth Classic devices, The name stands for (Sorting Factory Robotic Arm ESP32-S)


// Constants for Timing for Servos , Bluetooth and etc

#define SERVO_STEP_INTERVAL 50     // the time between each change in servo motor movement for stable and smooth robotic arm movement (50ms)
#define SERVO_WAKEUP_INTERVAL 500  // NEW: Increased to 500ms interval between energizing each servo at startup so each servo settles before the next draws current
#define LED_BLINK_INTERVAL 500     // the time between each blink for the Blue builtin_LED to determine Bluetooth Connection State (500ms)
#define BT_RX_TIMEOUT 150          // NEW: Increased to 150ms after the last received character so Bluetooth SPP jitter does not split long commands into partial valid angles
#define EMERGENCY_TIMEOUT_MS 60000 // Wait 1 minute (60,000ms) in Emergency State before auto-returning HOME
#define SERVO_SWITCH_DELAY 200     // Wait 200ms after one servo finishes moving before starting the next servo for stability
#define SORT_STEP_DELAY 300        // Wait 300ms between each sorting step (Grab, Lift, Move to Bin, Release, Home) for stability


// Assumed Robotic Arm Angles (for now) 
// Joint Order: [0]=Base, [1]=Shoulder, [2]=Elbow, [3]=Wrist_Roll, [4]=Wrist_Pitch, [5]=Gripper

#define GRIPPER_OPEN_ANGLE 30   // Assumed angle where the gripper fingers are open
#define GRIPPER_CLOSE_ANGLE 110 // Assumed angle where the gripper fingers are Close
#define LIFT_SHOULDER_ANGLE 105 // Assumed safe lifted shoulder angle to clear the platform and bin walls
#define LIFT_ELBOW_ANGLE 85     // Assumed safe lifted elbow angle during transport

// AUTO: Physical Arm Dimensions in cm (Temporary defaults - measure center-to-center later!)
#define ARM_H_BASE 10.0f          // AUTO: Vertical height from table surface to Servo 2 (Shoulder) center in cm
#define ARM_L1 12.0f              // AUTO: Distance from Servo 2 (Shoulder) center to Servo 3 (Elbow) center in cm
#define ARM_L2 12.0f              // AUTO: Distance from Servo 3 (Elbow) center to Servo 5 (Wrist Pitch) center in cm
#define ARM_L3 11.0f              // AUTO: Distance from Servo 5 (Wrist Pitch) center to middle of Gripper fingers in cm
#define AUTO_Z_PICK 1.5f          // AUTO: Fixed grabbing height above the table (1.5 cm from object base)
#define AUTO_APPROACH_OFFSET 4.0f // AUTO: Stop 4.0 cm before the object, open gripper, then move forward smoothly

// AUTO-S2: Origin Point Offset relative to Robot Base Center (in cm)
// Measure from the CENTER of Robot Base to your chosen Origin (0,0) on the table:
#define ORIGIN_OFFSET_X 0.0f  // AUTO-S2: +Right / -Left (0.0 if Origin is centered in front of Base)
#define ORIGIN_OFFSET_Y 22.0f // AUTO-S2: Forward distance from Base center to Origin (Temporary default: 22 cm)

// AUTO-S2: Gripper Tilt Angle during Pick (0.0 = flat horizontal, -20.0 = tilted slightly down so Servo 6 clears table)
#define AUTO_GRIPPER_PITCH_DEG -20.0f // AUTO-S2: Keeps gripper fingers at 1.5 cm while lifting Servo 5 & 6 off the table

// AUTO-S2: Servo Mechanical Calibration (Change ONLY these in Stage 4 if a joint moves backwards or needs zero-shift)
#define BASE_CENTER_ANGLE 90.0f          // AUTO-S2: Base servo angle when pointing straight forward (+Y)
#define BASE_DIR -1                      // AUTO-S2: Direction (+1 or -1). If Base turns opposite to X, flip sign!
#define SHOULDER_VERTICAL_ANGLE 90.0f    // AUTO-S2: Shoulder servo angle when Link L1 stands straight UP (90 deg)
#define SHOULDER_DIR -1                  // AUTO-S2: Direction (+1 or -1). -1 means smaller angle tilts forward/down
#define ELBOW_90_ANGLE 90.0f             // AUTO-S2: Elbow servo angle when L1 and L2 form an exact 90-degree L-shape
#define ELBOW_DIR 1                      // AUTO-S2: Direction (+1 or -1). +1 means larger angle opens elbow wider
#define WRIST_ROLL_FLAT_ANGLE 90         // AUTO-S2: Wrist Roll angle where gripper fingers open sideways (left-right)
#define WRIST_PITCH_STRAIGHT_ANGLE 90.0f // AUTO-S2: Wrist Pitch angle when gripper is straight in line with L2
#define WRIST_PITCH_DIR 1                // AUTO-S2: Direction (+1 or -1). +1 means larger angle pitches gripper UP

// BIN-MON: Ultrasonic Sensors & Bin Memory Configuration
#define NUM_BINS 3                      // BIN-MON: Total number of sorting areas/bins behind the robot
#define ULTRASONIC_CHECK_INTERVAL 300   // BIN-MON: Read ONE ultrasonic sensor every 300ms (prevents acoustic cross-talk between sensors)
#define ULTRASONIC_TIMEOUT_US 6000      // BIN-MON: Max echo wait time in microseconds (~100 cm max range, keeps loop fast)
#define BIN_DIST_TOLERANCE_CM 4.0f      // BIN-MON: Allowed tolerance around empty baseline distance (e.g., 40cm +/- 4cm = empty)
#define EMPTY_CONFIRM_STREAK 3          // BIN-MON: Require 3 consecutive "empty" readings before resetting a bin counter to 0 (anti-noise)

// BIN-MON: Best ESP32 38-Pin GPIOs for the 3 Ultrasonic Sensors (Grouped cleanly on the left side)
// Note: Power all 3 HC-SR04 (3.3V-5V version) from the ESP32 3.3V pin -> Direct connection, NO voltage divider needed!
const int BIN_TRIG_PIN[NUM_BINS] = {25, 26, 27}; // BIN-MON: Output TRIG pins -> Bin 1 (GPIO25), Bin 2 (GPIO26), Bin 3 (GPIO27)
const int BIN_ECHO_PIN[NUM_BINS] = {34, 35, 32}; // BIN-MON: Input ECHO pins  -> Bin 1 (GPIO34), Bin 2 (GPIO35), Bin 3 (GPIO32)

// BIN-MON: Baseline Empty Distance in cm for each Bin (Calibrate each bin separately with Serial Monitor!)
const float BIN_EMPTY_DIST_CM[NUM_BINS] = {40.0f, 40.0f, 40.0f}; // BIN-MON: Distance to fixed background component when bin is completely empty

// GRIP-FB: Gripper Tactile Pushbutton Feedback Configuration
// Wiring: One leg of each button to shared GND (Pin 32), other legs directly to GPIO16 (Pin 27) & GPIO17 (Pin 28) -> NO external resistors needed!
#define GRIP_BTN_LEFT_PIN 16          // GRIP-FB: Left gripper finger pushbutton (Pin 27 on ESP32 38-Pin, INPUT_PULLUP)
#define GRIP_BTN_RIGHT_PIN 17         // GRIP-FB: Right gripper finger pushbutton (Pin 28 on ESP32 38-Pin, INPUT_PULLUP)
#define GRIP_ENABLE_FEEDBACK true     // GRIP-FB: Set to false if testing BEFORE wiring the 2 pushbuttons (otherwise every grab reports GRIP_MISSED)
#define GRIP_CONTACT_DEBOUNCE_MS 30   // GRIP-FB: Both buttons must stay pressed for 30ms to confirm solid object contact
#define GRIP_DROP_DEBOUNCE_MS 120     // GRIP-FB: Either button must stay released for 120ms while carrying to confirm real slip/drop (ignores servo vibration)
#define GRIP_BASE_EXTRA_SQUEEZE 4     // GRIP-FB: Extra degrees to close AFTER both buttons click so object is held firmly (not barely touched)
#define GRIP_RETRY_SQUEEZE_STEP 4     // GRIP-FB: Additional tightening degrees added on each retry if object slipped during lift
#define MAX_GRIP_RETRIES 2            // GRIP-FB: Maximum automatic re-pick attempts if object slips during lift (prevents infinite loops)
#define RETRY_ON_TRANSIT_DROP false   // GRIP-FB: false = safe abort if dropped mid-air during SORT_TO_BIN (object is no longer at original pick spot)


// Finite State Machine (FSM) States

// High-Level System Operating Modes (Controlled by Mobile App Menu)

enum SystemMode {
  MODE_STANDBY = 0,     // Initial state after Bluetooth connect, waiting for 'M' (Manual) or 'A' (Auto)
  MODE_MANUAL_MENU = 1, // Entered Manual Mode ('M'), waiting to choose Sub-Mode ('1' Arm Control or '2' Manual Sort)
  MODE_ARM_CONTROL = 2, // Sub-Mode 1: Direct joint angle control (e.g., "0:90,2:45")
  MODE_MANUAL_SORT = 3, // Sub-Mode 2: 3-Bin sorting via single-letter commands (R,B,G / S,T,C / P,L,Z)
  MODE_AUTO_SORT = 4    // AUTO: Automatic AI Sorting Mode (receives "LETTER,X,Y" like "R,4.5,16.0")
};

// IN Manual Mode 

// Manual Arm Control 

enum RobotState {
  STATE_INIT_SERVOS = 0, // sequential wakeup of the 6 servos at startup 
  STATE_WAIT_BT = 1,     // Waiting State until the Bluetooth Classic connection Between ESP32 and the mobile app becomes ready
  STATE_IDLE = 2,        // IDLE state after connection where everything is stopped until new commands received
  STATE_PARSE_CMD = 3,   // Message Received from mobile app and decision (Manual Move, Sorting Bin, or Home)
  STATE_MOVING = 4,      // The State where the servo motors are moving smoothly (single move or multi-step sorting)
  STATE_FEEDBACK = 5,    // The State where the mission completed and the ESP32 sends DONE / SORT_DONE to Mobile App
  STATE_EMERGENCY = 6    // Locked Emergency State: freezes arm for 1 min unless "CLEAR EMERGENCY" is received
};

// Manual Sorting & Automatic Sorting Steps

enum SortStep {
  SORT_NONE = 0,                  // Not in a sorting sequence (normal manual joint move or HOME command)
  SORT_PREPARE_OPEN = 1,          // Pre-Step (Only if gripper is closed): Open gripper in place before moving to pick platform
  SORT_PREPARE_HOME = 2,          // Pre-Step (Only if arm is not at HOME): Move arm safely to HOME_ANGLES with gripper open
  SORT_GRAB = 3,                  // Step 1: Close gripper on the object (stops dynamically when both pushbuttons press + extra squeeze!)
  SORT_LIFT = 4,                  // Step 2: Lift arm slightly upward so the object clears obstacles (monitors pushbuttons for slip/drop)
  SORT_TO_BIN = 5,                // Step 3: Rotate base and reach above the selected sorting bin (monitors pushbuttons for drop)
  SORT_RELEASE = 6,               // Step 4: Open gripper to drop the object into the bin
  SORT_LIFT_AFTER_RELEASE = 7,    // Step 5: Lift arm safely clear of the bin walls before rotating Base back to HOME
  SORT_RETURN_HOME = 8,           // NEW: Added comma to extend SortStep with safe pre-lift and descend-to-pick states
  SORT_PREPARE_LIFT = 9,          // NEW: Pre-Step (Only if arm is not at HOME and Base must rotate): Lift Shoulder & Elbow clear before moving to HOME
  SORT_DESCEND_TO_PICK = 10,      // NEW: Descend safely from HOME hover posture down to PICK_ANGLES around the object before closing gripper
  SORT_AUTO_CLOSE_GRIP = 11,      // AUTO-S3 Step A1: Close gripper in place before approaching the object
  SORT_AUTO_LIFT_SAFE = 12,       // AUTO-S3 Step A2: Lift Shoulder & Elbow to safe clearance height before rotating Base
  SORT_AUTO_ALIGN_BASE = 13,      // AUTO-S3 Step A3: Rotate Base and align wrists toward target (X, Y) while lifted clear
  SORT_AUTO_TO_PRE_PICK = 14,     // AUTO-S3 Step A4: Descend smoothly (coordinated) to Pre-Pick posture (4cm before object, gripper closed)
  SORT_AUTO_OPEN_GRIP = 15,       // AUTO-S3 Step A5: Open gripper fully in place right in front of the object
  SORT_AUTO_ADVANCE_TO_PICK = 16, // AUTO-S3 Step A6: Glide forward 4cm (coordinated) so object sits inside gripper -> then hands off to SORT_GRAB
  SORT_ABORT_OPEN_GRIP = 17       // GRIP-FB: Safe abort step (if object missed or dropped) -> opens gripper, lifts clear, and returns HOME
};


// PINOUT Definitions

#define STATUS_LED_PIN 2 // define for the BLUE BUILT_IN LED IN ESP32-S BOARD THAT are connected to GPIO2 to work as indication for Bluetooth State


// Hardware, Bluetooth & Memory Objects

Adafruit_PWMServoDriver pwm = Adafruit_PWMServoDriver(PCA9685_ADDR); // create Object of the PCA9685 DRIVER library passing its I2C address (PCA9685_ADDR) and naming it "pwm"
BluetoothSerial SerialBT; // create Object of the BluetoothSerial library to manage Bluetooth Classic connection, receiving, and sending data
Preferences binPrefs; // BIN-MON: Object to read and write bin counters permanently in ESP32 NVS Flash memory

// Global Variables 

// Angles
int currentAngle[NUM_SERVO] = {90, 75, 110, 90, 90, GRIPPER_OPEN_ANGLE}; // Starts at safe HOME posture
int targetAngle[NUM_SERVO]  = {90, 75, 110, 90, 90, GRIPPER_OPEN_ANGLE}; // Matches initial safe HOME posture
int activeBinAngles[NUM_SERVO];  // Temporary array storing the target angles of the currently selected bin (Bin 1, 2, or 3)
int savedTargetAngle[NUM_SERVO]; // Backup array storing the interrupted target angles so "CLEAR EMERGENCY" can resume smoothly
int moveStartAngle[NUM_SERVO];   // AUTO-S3: Backup array storing each servo's starting angle at the beginning of a coordinated smooth move
// NEW: Per-Joint Mechanical Angle Safety Limits (Adjust after physical calibration to prevent gear stall or frame collision)
const int SERVO_MIN_ANGLE[NUM_SERVO] = {0, 20, 20, 0, 0, GRIPPER_OPEN_ANGLE};    // NEW: Minimum safe mechanical angle for each of the 6 joints
const int SERVO_MAX_ANGLE[NUM_SERVO] = {180, 160, 160, 180, 180, GRIPPER_CLOSE_ANGLE}; // NEW: Maximum safe mechanical angle for each of the 6 joints
// NEW: Safe Startup Wakeup Order (Energizes Gripper, Shoulder, Elbow, and Wrists BEFORE rotating Base so the arm lifts clear of obstacles first)
const int WAKEUP_ORDER[NUM_SERVO] = {5, 1, 2, 3, 4, 0}; // NEW: Physical servo wakeup sequence to prevent Base from snapping while arm is lowered
// Safe Ready Posture (Hovering right above the Blue Pick Platform with Gripper Open)
const int HOME_ANGLES[NUM_SERVO] = {90, 75, 110, 90, 90, GRIPPER_OPEN_ANGLE};
// NEW: Lowered Pick Posture (Descends from safe HOME hover down around the object on the Blue Pick Platform before grabbing)
const int PICK_ANGLES[NUM_SERVO] = {90, 65, 120, 90, 90, GRIPPER_OPEN_ANGLE}; // NEW: Target angles to reach down to the object on the pick platform (calibrate on hardware)
// Target Angles above the 3 Inline Sorting Bins (Base + Reach adjusted for Near, Middle, Far bins)
const int BIN1_ANGLES[NUM_SERVO] = {55, 80, 105, 90, 90, GRIPPER_CLOSE_ANGLE}; // Bin 1: Red (R) | Square (S) | Paper (P)
const int BIN2_ANGLES[NUM_SERVO] = {35, 70, 115, 90, 90, GRIPPER_CLOSE_ANGLE}; // Bin 2: Blue (B) | Triangle (T) | Plastic (L)
const int BIN3_ANGLES[NUM_SERVO] = {15, 60, 125, 90, 90, GRIPPER_CLOSE_ANGLE}; // Bin 3: Green (G) | Circle (C) | Glass (Z)
// AUTO: Variables to store the latest target coordinates (X, Y) received from Mobile App AI
float autoTargetX = 0.0f; // AUTO: Target object X position in cm (relative to chosen Table Origin)
float autoTargetY = 0.0f; // AUTO: Target object Y position in cm (relative to chosen Table Origin)
// AUTO-S2: Computed 6-servo angles for Automatic Mode (filled by Inverse Kinematics)
int autoPrePickAngles[NUM_SERVO]; // AUTO-S2: Posture 4 cm BEFORE the object (Gripper Closed during approach)
int autoPickAngles[NUM_SERVO];    // AUTO-S2: Posture AT the object center (Gripper Open, ready to close and grab)
// BIN-MON: Bin Counters & Ultrasonic Monitoring Variables
int binCount[NUM_BINS] = {0, 0, 0};    // BIN-MON: Current item count stored for Bin 1 [0], Bin 2 [1], and Bin 3 [2]
int emptyStreak[NUM_BINS] = {0, 0, 0}; // BIN-MON: Counts consecutive empty ultrasonic readings per bin to avoid false resets from noise
int activeBinIndex = -1;               // BIN-MON: Tracks which bin (0, 1, or 2) is targeted by the current sorting cycle (-1 = none)
int nextBinToScan = 0;                 // BIN-MON: Round-robin index (0 -> 1 -> 2) so only ONE ultrasonic fires every 300ms
// GRIP-FB: Gripper Tactile Pushbutton Tracking Variables
bool isAutoSortingCycle = false;       // GRIP-FB: Remembers whether the active sorting cycle is Auto (true) or Manual (false) so slip retries use the right path
bool gripContactLocked = false;        // GRIP-FB: Becomes true once both gripper pushbuttons stay pressed for GRIP_CONTACT_DEBOUNCE_MS
int gripRetryCount = 0;                // GRIP-FB: Counts how many re-pick retries were attempted on the current object (0..MAX_GRIP_RETRIES)
int gripAbortReason = 0;               // GRIP-FB: 0 = Normal (SORT_DONE) | 1 = Missed Grab (GRIP_MISSED) | 2 = Dropped Object (OBJECT_DROPPED)

// States
SystemMode currentMode = MODE_STANDBY;        // Tracks which screen/mode the mobile app is currently operating in
RobotState currentState = STATE_INIT_SERVOS;  // Starts in STATE_INIT_SERVOS to wake up servos safely one-by-one before Bluetooth starts
RobotState stateBeforeEmergency = STATE_IDLE; // Stores the robot state right before Emergency Stop so CLEAR EMERGENCY returns to the right state
SortStep currentSortStep = SORT_NONE;         // Tracks which step of the sorting sequence is currently running
bool deviceConnected = false;                 // Stores the current Bluetooth Classic connection state between ESP32-S and Mobile App
bool prevDeviceConnected = false;             // NEW: Tracks previous Bluetooth connection state to detect exact disconnect and reconnect transitions
bool isBtStarted = false;                     // Flag indicating whether Bluetooth Classic has been started after all 6 servos finish waking up
bool ledState = LOW;                          // To Store the current state of the Blue Builtin_LED (will be reversed each 500 ms)
bool pcaConnected = false;                    // Flag that stores whether the PCA9685 hardware is physically detected on I2C (true) or running in simulation mode (false)
int wakeupServoIndex = 0;                     // Counter (0 to 5) tracking which servo is being energized next during STATE_INIT_SERVOS

// Flags
bool newCommandReceived = false;           // Flag raised when a new normal command arrives from the mobile app over Bluetooth Classic
bool emergencyStopFlag = false;            // Priority flag raised immediately if mobile sends 'E' or 'STOP' during motion
String receivedCommand = "";               // a Variable that Stores the messages coming from the mobile app
String btRxBuffer = "";                    // Temporary text buffer that collects incoming Bluetooth Classic characters until a full command finishes
bool btRxOverflow = false;                 // NEW: Flag raised if an incoming Bluetooth command exceeds 63 bytes so truncated commands are rejected instead of executed
bool clearEmergencyFlag = false;           // Priority flag raised when mobile sends "CLEAR EMERGENCY" during the 1-min window
bool isSortingTask = false;                // True when executing a sorting cycle, false for single manual moves
bool pausedSortOnDisconnect = false;       // True when Bluetooth disconnects mid-sorting so the robot remembers its last angles and resumes sorting on reconnect
bool returningFromEmergency = false;       // Flag to allow auto-homing after emergency timeout even if Bluetooth is disconnected
bool btDisconnectedDuringEmergency = false;// NEW: True if Bluetooth disconnected while locked in Emergency or auto-homing so menu mode resets cleanly afterwards
bool homingLiftPending = false;            // NEW: True during Phase 1 of safe homing (lifting Shoulder & Elbow clear before Phase 2 rotates Base to HOME_ANGLES)
bool waitingServoSwitch = false;           // True during the stability pause after one servo finishes before starting the next servo
bool waitingSortStepDelay = false;         // True during the stability pause between finishing one sorting step and starting the next step
bool useCoordinatedMove = false;           // AUTO-S3: True during synchronized proportional 1-servo-at-a-time movement (Pre-Pick descent & 4cm forward advance)

// Timers
unsigned long lastServoMoveTime = 0;       // To Store the time by ms which happen in it that the servo did its last move
unsigned long lastServoWakeupTime = 0;     // To Store the time by ms of the last servo wakeup during startup
unsigned long lastLedBlinkTime = 0;        // To Store the time by ms which happen in it that the Blue Builtin_LED changed its state 
unsigned long lastBtCharTime = 0;          // Stores the exact time in ms when the last Bluetooth Classic character arrived (for timeout flushing)
unsigned long emergencyStartTime = 0;      // Stores the exact time in ms when Emergency Stop was triggered
unsigned long lastServoSwitchTime = 0;     // Stores the exact time in ms when a servo finished moving to start the switch stability pause
unsigned long sortStepDelayStartTime = 0;  // Stores the exact time in ms when a sorting step finished to start the inter-step stability pause
unsigned long lastUltrasonicTime = 0;      // BIN-MON: Stores the exact time in ms of the last ultrasonic sensor reading
unsigned long gripContactStartTime = 0;    // GRIP-FB: Timestamp when both gripper buttons first pressed together (for contact debounce)
unsigned long gripDropStartTime = 0;       // GRIP-FB: Timestamp when either gripper button first released while carrying (for drop debounce)


// Function Prototypes (Declaration of functions Below the void loop)
int angleToPulse(int angle);
void setupPCA9685();
bool wakeupServosNonBlocking();
void setTargetAnglesFromArray(const int angles[]);
void startCoordinatedMove(const int destAngles[]); // AUTO-S3: Prototype for synchronized proportional 1-servo-at-a-time motion
void startSafeReturnHome(); // NEW: Prototype for two-phase safe homing (lifts Shoulder & Elbow before rotating Base)
bool updateServoSmooth();
bool updateSortingSequence();
void setupBT();
void readBTData();
void sendBTMessage(String message);
void updateStatusLED();
int processIncomingCommand(String cmd);
bool parseCommand(String cmd);
bool isValidFloatString(String s);                                  // AUTO: Checks if text is a real number like "-4.5" or "16"
bool selectBinByLetter(char letter);                                // AUTO/BIN-MON: Loads BIN1, BIN2, or BIN3 angles and sets activeBinIndex
bool parseAutoCommand(String cmd, char &outLetter, float &outX, float &outY); // AUTO: Splits and validates "LETTER,X,Y"
bool solveArmIKForPoint(float baseAngleDeg, float reachR, float targetZ, int gripperAngle, int outAngles[]); // AUTO-S2: Calculates 6 servo angles for one (R, Z) point
bool calculateAutoPickPostures(float appX, float appY);           // AUTO-S2: Computes both Pre-Pick and Pick postures + safety checks
void printAngleArray(const char* label, const int angles[]);     // AUTO-S2: Helper to print all 6 servo angles cleanly on Serial Monitor
void setupBinMemoryAndSensors();           // BIN-MON: Initializes ultrasonic pins and loads saved bin counters from ESP32 Flash
void saveBinCount(int binIdx);             // BIN-MON: Saves one bin's counter permanently to ESP32 Flash (NVS)
float readUltrasonicCm(int binIdx);        // BIN-MON: Measures distance in cm for one ultrasonic sensor (returns -1.0 if timeout/error)
void sendBinCountsBT();                    // BIN-MON: Sends "BINS:c1,c2,c3" to Mobile App via Bluetooth
void verifyAllBinsWithUltrasonic();        // BIN-MON: Scans all 3 bins once (used on connect) and resets any bin confirmed empty
void updateUltrasonicMonitoring();         // BIN-MON: Non-blocking periodic background monitor (runs ONLY when robot is IDLE or waiting for BT)
void setupGripperButtons();                // GRIP-FB: Initializes GPIO16 and GPIO17 with internal INPUT_PULLUP
bool areBothGripButtonsPressed();          // GRIP-FB: Returns true (1) ONLY when BOTH left and right gripper pushbuttons are pressed
void startGripAbortSequence(int reason);   // GRIP-FB: Safely aborts sorting (opens gripper -> lifts -> HOME) when object missed or dropped
void startGripRetrySequence();             // GRIP-FB: Retries picking the same object with tighter squeeze after slip during lift


void setup() {
  Serial.begin(115200);  // To open the serial monitor on LAPTOP with speed of "115200" to follow up with the changes 
  pinMode(STATUS_LED_PIN, OUTPUT);   // To pinout the blue built_in LED as OUTPUT
  digitalWrite(STATUS_LED_PIN, LOW);  // When the ESP32-S start the led will be off

  setupPCA9685();  // To turn on The I2C and PCA9685 chip (servos wake up gently one-by-one in STATE_INIT_SERVOS)
  setupBinMemoryAndSensors(); // BIN-MON: Setup ultrasonic pins and load last saved bin counters from ESP32 NVS Flash memory
  setupGripperButtons(); // GRIP-FB: Setup the 2 gripper tactile pushbuttons on GPIO16 & GPIO17 with internal pull-up resistors
  // Note: setupBT() is called inside STATE_INIT_SERVOS only after all 6 servos finish waking up gently to avoid RF power spikes during startup

  Serial.println("ESP32-S Ready, waking up servos gently...");  // Initializing confirming message
}


void loop() {
  updateStatusLED();  // So the led is always indicates the Bluetooth connection State

  // Update Bluetooth Classic connection state and read any incoming data without blocking the loop
  if (isBtStarted) { // Only check Bluetooth Classic after setupBT() has started it at the end of STATE_INIT_SERVOS
    deviceConnected = SerialBT.hasClient(); // Check if a mobile app is currently connected to ESP32-S via Bluetooth Classic

    // NEW: Detect exact Bluetooth reconnect and disconnect edges during Emergency or Auto-Homing so mobile app stays synchronized
    if (!prevDeviceConnected && deviceConnected) { // NEW: Rising edge -> mobile app just reconnected via Bluetooth Classic
      if (currentState == STATE_EMERGENCY) { // NEW: If robot is still locked in Emergency State when app reconnects, notify it immediately
        sendBTMessage("LOCKED:SEND CLEAR"); // NEW: Inform the reconnected mobile app that the robot is still locked in Emergency mode
        Serial.println("BT Reconnected during STATE_EMERGENCY -> Sent LOCKED:SEND CLEAR"); // NEW: Log reconnect status on Serial Monitor
      } else if (returningFromEmergency) { // NEW: If robot is currently auto-homing after emergency timeout when app reconnects, notify it
        sendBTMessage("EMERGENCY_TIMEOUT"); // NEW: Inform the reconnected mobile app that the arm is currently returning HOME
        Serial.println("BT Reconnected during Emergency Auto-Home -> Sent EMERGENCY_TIMEOUT"); // NEW: Log reconnect status on Serial Monitor
      }
    }
    if (prevDeviceConnected && !deviceConnected) { // NEW: Falling edge -> mobile app just disconnected
      if (currentState == STATE_EMERGENCY || returningFromEmergency) { // NEW: Record that Bluetooth dropped during Emergency or Auto-Home
        btDisconnectedDuringEmergency = true; // NEW: Flag ensures menu mode resets cleanly to STANDBY once Emergency or Auto-Home finishes
      }
    }
    prevDeviceConnected = deviceConnected; // NEW: Store current connection state for edge detection on the next loop cycle

    readBTData(); // Read incoming Bluetooth Classic characters and raise priority/normal command flags immediately
  }

  // Ignore any emergency flag while servos are still waking up sequentially at startup
  if (currentState == STATE_INIT_SERVOS && emergencyStopFlag) { // Protect STATE_INIT_SERVOS so no servo stays un-energized during startup
    emergencyStopFlag = false; // Clear the emergency flag until all 6 servos finish waking up
  }

  // 1. Highest Priority Guard: Enter STATE_EMERGENCY immediately on 'E' or 'STOP'
  if (emergencyStopFlag) {  // Check if the mobile app sent an Emergency Stop command ('E' or 'STOP') at any moment
    emergencyStopFlag = false;  // Reset the emergency stop flag after reading it so it doesn't trigger repeatedly
    clearEmergencyFlag = false; // Clear any pending clear-emergency flag to ensure safety
    newCommandReceived = false; // Remove any queued command so nothing executes during emergency
    waitingServoSwitch = false; // Cancel any active pause between servos so resuming starts cleanly
    waitingSortStepDelay = false; // Cancel any active pause between sorting steps so resuming starts cleanly

    // Only save target angles and start timer if we aren't already in STATE_EMERGENCY
    if (currentState != STATE_EMERGENCY) {  // Check that the robot is not already locked in STATE_EMERGENCY so we don't overwrite the saved angles or reset the timer
      stateBeforeEmergency = currentState; // Save the exact state before Emergency Stop so CLEAR EMERGENCY knows whether to resume moving or return to IDLE
      for (int i = 0; i < NUM_SERVO; i++) {  // Repeat the Order for each of the 6 Servos
        savedTargetAngle[i] = targetAngle[i]; // Save the angle each servo was heading to before stopping, in case we resume later
        targetAngle[i] = currentAngle[i];     // Make the target angle equal to the current angle so all servos freeze immediately in place
      }
      emergencyStartTime = millis(); // Record the exact time in ms when Emergency Stop happened to start counting 1 minute
      currentState = STATE_EMERGENCY; // Move the robot immediately into the locked Emergency State
      sendBTMessage("EMERGENCY_STOPPED"); // Send confirmation message to the mobile app that the robot has stopped
      Serial.println("!!! STATE_EMERGENCY ACTIVE -> 1-Minute Timer Started !!!"); // Print alert on Serial Monitor to follow up with the emergency state
    }
  }

  // Ignore stray "CLEAR EMERGENCY" commands if the robot is not in STATE_EMERGENCY
  if (currentState != STATE_EMERGENCY && clearEmergencyFlag) { // If the robot is not in Emergency State and a "CLEAR EMERGENCY" command arrived
    clearEmergencyFlag = false; // Ignore it and reset the flag so it doesn't stay stuck
  }

  // 2. Safety Guard: Handle Bluetooth Disconnect (Pause & Remember Sorting, or Reset Manual Control)
  if (currentState != STATE_INIT_SERVOS && currentState != STATE_EMERGENCY && !returningFromEmergency && !deviceConnected && currentState != STATE_WAIT_BT) {
    newCommandReceived = false;    // Remove any command 
    btRxBuffer = "";               // Clear any partial Bluetooth text left in the buffer upon disconnect
    btRxOverflow = false;          // NEW: Clear any partial overflow flag upon disconnect
    waitingServoSwitch = false;    // Reset the servo switch pause flag if Bluetooth disconnected
    waitingSortStepDelay = false;  // Reset the sorting step pause flag if Bluetooth disconnected

    if (isSortingTask) { // If Bluetooth disconnected in the middle of a sorting operation, keep last angles and sorting progress to resume on reconnect
      pausedSortOnDisconnect = true; // Raise flag so STATE_WAIT_BT resumes sorting directly from the last reached angles when Bluetooth reconnects
      currentState = STATE_WAIT_BT; // Pause the arm safely in place and wait for mobile reconnection
      Serial.println("BT Disconnected during Sorting! Paused at last angles -> Waiting to Reconnect..."); // Print status message on Serial Monitor
    } else { // Otherwise, robot was not in a sorting task (idle or manual arm control)
      for (int i = 0; i < NUM_SERVO; i++) { // Repeat for each of the 6 servos
        targetAngle[i] = currentAngle[i]; // Sync targetAngle with currentAngle so servos never jump back to old interrupted angles after reconnect
      }
      currentSortStep = SORT_NONE;   // Cancel any active sorting step if Bluetooth disconnected
      isSortingTask = false;         // Reset the sorting task flag back to false
      isAutoSortingCycle = false;    // GRIP-FB: Clear sorting mode flag on disconnect
      activeBinIndex = -1;           // BIN-MON: Clear active bin index since no sorting task is running
      gripAbortReason = 0;           // GRIP-FB: Clear any pending abort reason
      gripRetryCount = 0;            // GRIP-FB: Reset retry counter
      gripContactLocked = false;     // GRIP-FB: Reset gripper contact lock
      homingLiftPending = false;     // NEW: Cancel any pending two-phase manual homing lift if Bluetooth disconnected
      useCoordinatedMove = false;    // AUTO-S3: Clear coordinated move flag if Bluetooth disconnected outside a sorting task
      pausedSortOnDisconnect = false; // Ensure paused sorting flag is cleared
      currentMode = MODE_STANDBY;    // Reset the mobile menu mode back to STANDBY so the next connection starts fresh
      currentState = STATE_WAIT_BT;  // Return the Robot to the waiting to connect state
      Serial.println("BT Disconnected!!! , Returning to WAIT_BT_STATE");  // Print message to follow up with the change appears in Serial Monitor
    }
  }

  // BIN-MON: Monitor bins with ultrasonic sensors ONLY when the arm is completely stationary (IDLE or WAIT_BT) so the moving arm never causes false readings
  if (currentState == STATE_IDLE || currentState == STATE_WAIT_BT) {
    updateUltrasonicMonitoring();
  }

  // 3. Main Finite State Machine (FSM)
  switch (currentState) {    // To look at currentState Value then jump to the Case of this value

    // State 0: Sequential Servo Wakeup at Startup (500ms per servo)
    case STATE_INIT_SERVOS: {  // if currentState == STATE_INIT_SERVOS , The "{}" after the ":" because a new Variable "allAwake" has meaning in this case only
      bool allAwake = wakeupServosNonBlocking(); // Call the wakeup function to energize one servo every 500ms 
      if (allAwake) { // Check if all 6 servos finished waking up gently
        setupBT(); // Start Bluetooth Classic ("SFRA_ESP") only after all 6 servos are safely awake
        currentState = STATE_WAIT_BT; // yes? move to the next state to wait for mobile Bluetooth connection
        Serial.println("All Servos Initialized Gently -> Bluetooth Classic Started, Waiting for Connection..."); // Printing confirming message
      }
      break;   // The work in this case is done, move out of the switch and check the condition of other cases if you are going to jump into them
    }

    // State 1: Waiting for the Mobile App Connection with ESP32-S
    case STATE_WAIT_BT:   // if currentstate == STATE_WAIT_BT 
      if (deviceConnected) {  // Check if ESP32-S Connected to the Mobile app
        newCommandReceived = false; // Clear any leftover command flag right when a new Bluetooth connection is established
        btRxBuffer = ""; // Clear any leftover text in the Bluetooth buffer right when connected
        btRxOverflow = false; // NEW: Clear any leftover buffer overflow flag right when connected
        if (pausedSortOnDisconnect) { // Check if we were paused mid-way through a sorting sequence before Bluetooth disconnected
          pausedSortOnDisconnect = false; // Clear the paused sorting flag since we are now resuming
          gripContactStartTime = 0; // GRIP-FB: Reset debounce timers so disconnect pause never triggers a false instant timeout
          gripDropStartTime = 0;    // GRIP-FB: Reset drop timer cleanly on reconnect
          sendBTMessage(currentMode == MODE_AUTO_SORT ? "MODE:AUTO_SORT" : "MODE:MANUAL_SORT"); // AUTO-S3: Sync mobile app screen/state back to whichever sorting mode was paused (Auto or Manual)
          sendBTMessage("SORT_RESUMED"); // Inform the mobile app that the interrupted sorting sequence is continuing from its last angles
          sendBinCountsBT(); // BIN-MON: Send current bin counts so the reconnected mobile app stays synchronized
          Serial.println("BT Reconnected -> Resuming Sorting from Last Angles"); // Print confirming message on Serial Monitor
          currentState = STATE_MOVING; // Resume directly into STATE_MOVING from the exact last currentAngle[] and currentSortStep
        } else { // Normal fresh Bluetooth connection
          currentMode = MODE_STANDBY; // Ensure the system always starts in the main STANDBY menu when connected
          verifyAllBinsWithUltrasonic(); // BIN-MON: Check all 3 ultrasonic sensors before sending counts to detect if any bin was emptied while disconnected/powered off
          sendBTMessage("MODE:STANDBY"); // NEW: Inform mobile app that ESP32-S is ready in MODE_STANDBY so app and firmware stay synchronized
          sendBinCountsBT(); // BIN-MON: Send "BINS:c1,c2,c3" from ESP32 memory to Mobile App right after connect (before entering any sorting mode)
          currentState = STATE_IDLE;  // if yes move to the next state
          Serial.println("BT Connected , Entering IDLE State");   // Printing confirming message
        }
      }
      break;   // The work in this case is done, move out of the switch and check the condition of other cases if you are going to jump into them

    // State 2: Connected & Waiting for New Command from mobile app
    case STATE_IDLE:  // if currentstate == STATE_IDLE
      if (newCommandReceived) {  // Since the Robot Becomes ready, it checks if there are any new commands
        newCommandReceived = false;  // yes? close the flag after you read it so the same message didn't get read twice
        currentState = STATE_PARSE_CMD;   // then move to the next state
      }
      break;  // The work in this case is done, move out of the switch and check the condition of other cases if you are going to jump into them

    // State 3: Check & Validate Incoming Command from mobile app
    case STATE_PARSE_CMD: {   // if currentstate == STATE_PARSE_CMD , The "{}" after the ":" because a new Variable "cmdResult" has meaning in this case only
      int cmdResult = processIncomingCommand(receivedCommand);  // The message from mobile app gets sent to "processIncomingCommand" function and the return value (0=Error, 1=Mode Changed, 2=Move/Sort) gets stored in "cmdResult"
      if (cmdResult == 2) {  // checking if the command is a valid servo movement or sorting command
        Serial.println("Valid Command -> Time to Move Servo Motors");  // true? means that the sent command was correct so we print a confirming message in the serial monitor
        sendBTMessage(isSortingTask ? "SORTING..." : "Moving..."); // Send immediate acknowledgment message to the mobile app ("SORTING..." if sorting cycle, or "Moving..." if manual arm move)
        currentState = STATE_MOVING;  // then move to the next state
      } else if (cmdResult == 1) {  // checking if the command was only a menu/mode switch (like M, A, 1, 2, 0, BINS) or an already-handled error (like OUT_OF_REACH)
        currentState = STATE_IDLE;  // Confirmation was already sent, so return directly to IDLE State to wait for the next command
      } else {  // cmdResult was 0 (invalid command or sent in the wrong mode)
        Serial.print("Invalid Command Received: "); // Print invalid command warning prefix on Serial Monitor before printing the rejected text
        Serial.println(receivedCommand); // Print the exact rejected command text on Serial Monitor for debugging
        sendBTMessage("ERROR, Try again");  // send a message to the user of the mobile app to let him know he wrote the wrong command
        currentState = STATE_IDLE;  // move backward to the IDLE State
      }
      break;   // The work in this case is done, move out of the switch and check the condition of other cases if you are going to jump into them
    }

    // State 4: Move Servo Motors Smoothly until Target Reached
    case STATE_MOVING: {   // if currentstate == STATE_MOVING , The "{}" after the ":" because new Variables have meaning in this case only
      if (newCommandReceived) { // Check if the user sent another normal command while the arm is still moving or sorting
        newCommandReceived = false; // Clear the flag and ignore the command so it doesn't interrupt the current movement
        sendBTMessage("BUSY"); // Tell the mobile app that the robot is currently busy executing a task
        Serial.println("Command Rejected -> Robot is BUSY"); // Print notice on Serial Monitor that an extra command was blocked
      }

      bool missionComplete = false; // Variable to store whether the full movement or sorting sequence has finished
      if (isSortingTask) { // Check if the robot is currently running an automatic or manual sorting sequence
        missionComplete = updateSortingSequence(); // Advance step-by-step through Approach, Grab, Lift, Move to Bin, Release, Lift Clear, and Return Home
      } else { // Otherwise, it is a normal single-step manual movement (Arm Control or HOME)
        missionComplete = updateServoSmooth();  // in each cycle "updateServoSmooth" function get called and stores its value in "missionComplete" , as long as it's false, the servo motors move 1 angle degree each 50ms
        if (missionComplete && homingLiftPending) { // NEW: Check if Phase 1 (safe vertical lift) of homing finished and Phase 2 (move to HOME_ANGLES) is waiting
          homingLiftPending = false; // NEW: Clear lift-pending flag before starting Phase 2 of homing
          setTargetAnglesFromArray(HOME_ANGLES); // NEW: Now that Shoulder & Elbow are lifted clear, rotate Base and move all joints to HOME_ANGLES
          missionComplete = false; // NEW: Keep FSM in STATE_MOVING until all joints finish reaching HOME_ANGLES
          Serial.println("Safe Home Lift Done -> Returning to HOME_ANGLES..."); // NEW: Print homing phase transition on Serial Monitor
        }
      }

      if (missionComplete) {   // check the value of missionComplete
        currentState = STATE_FEEDBACK;  // true? means all the servo motors reached to their target angle so move to the next state
      }
      break;  // The work in this case is done, move out of the switch and check the condition of other cases if you are going to jump into them
    }

    // State 5: Send Confirmation to Mobile App & Return to IDLE
    case STATE_FEEDBACK:  // if currentstate == STATE_FEEDBACK , note this is software code feedback not real feedback
      if (isSortingTask) { // Check if the finished task was a full sorting cycle (or a gripper-aborted cycle)
        if (gripAbortReason == 1) { // GRIP-FB: Gripper closed completely without touching an object
          sendBTMessage("GRIP_MISSED"); // Inform Mobile App that no object was detected inside the gripper
          Serial.println("Sorting Aborted (No Object Detected) -> Sent GRIP_MISSED");
        } else if (gripAbortReason == 2) { // GRIP-FB: Object slipped mid-transit or exceeded max retries
          sendBTMessage("OBJECT_DROPPED"); // Inform Mobile App that the object was dropped so AI/user can handle it
          Serial.println("Sorting Aborted (Object Dropped) -> Sent OBJECT_DROPPED");
        } else { // Normal successful sorting cycle
          sendBTMessage("SORT_DONE"); // sending a confirm "SORT_DONE" message to the mobile app
          Serial.println("Sorting Complete -> Sent SORT_DONE"); // print a confirming message in the serial monitor that SORT_DONE got sent to the mobile app
        }
        isSortingTask = false; // Reset the sorting task flag since the cycle is now finished
      } else { // Otherwise, it was a manual arm movement or HOME command
        sendBTMessage("DONE");  // sending a confirm "DONE" message to the mobile app
        Serial.println("Movement Complete -> Sent DONE");  // print a confirming message in the serial monitor that the Done message got sent to the mobile app
      }
      returningFromEmergency = false; // Clear emergency auto-homing flag here after feedback completes so Safety Guard #2 does not skip STATE_FEEDBACK
      homingLiftPending = false; // NEW: Ensure two-phase homing flag is always cleared once movement feedback completes
      useCoordinatedMove = false; // AUTO-S3: Ensure coordinated movement flag is always cleared after feedback completes
      activeBinIndex = -1; // BIN-MON: Ensure active bin index is always reset after task finishes
      isAutoSortingCycle = false; // GRIP-FB: Reset sorting mode flag after task finishes
      gripAbortReason = 0; // GRIP-FB: Reset abort reason back to normal
      gripRetryCount = 0; // GRIP-FB: Reset retry counter for the next object
      gripContactLocked = false; // GRIP-FB: Reset gripper contact lock
      if (btDisconnectedDuringEmergency) { // NEW: Check if Bluetooth had disconnected during Emergency/Auto-Home and reconnected before finishing
        btDisconnectedDuringEmergency = false; // NEW: Clear the emergency disconnect flag after handling mode reset
        currentMode = MODE_STANDBY; // NEW: Reset menu mode back to STANDBY so the freshly reconnected app starts in a known synchronized state
        if (deviceConnected) { // NEW: Notify the connected mobile app of the mode reset
          sendBTMessage("MODE:STANDBY"); // NEW: Sync mobile app back to Main Standby Menu
        }
      }
      currentState = deviceConnected ? STATE_IDLE : STATE_WAIT_BT; // Return to IDLE if connected, or WAIT_BT if disconnected during emergency auto-home
      break;  // The work in this case is done, move out of the switch and check the condition of other cases if you are going to jump into them

    // State 6: Locked Emergency State (Waits 1 Minute for "CLEAR EMERGENCY" or Auto-Returns HOME)
    case STATE_EMERGENCY:  // if currentstate == STATE_EMERGENCY , robot is frozen waiting up to 1 minute for "CLEAR EMERGENCY" or auto-homing
      if (clearEmergencyFlag) { // Check if the mobile app sent "CLEAR EMERGENCY" before the 1-minute timer expired
        clearEmergencyFlag = false; // Reset the clear emergency flag after reading it
        newCommandReceived = false; // Clear any leftover command flag
        gripContactStartTime = 0; // GRIP-FB: Reset button debounce timers so emergency pause time doesn't cause a false trigger on resume
        gripDropStartTime = 0;    // GRIP-FB: Reset drop timer cleanly on resume
        for (int i = 0; i < NUM_SERVO; i++) { // Repeat the Order for each of the 6 Servos
          targetAngle[i] = savedTargetAngle[i]; // Restore the saved destination angles so the arm continues from where it stopped
        }
        sendBTMessage("EMERGENCY_CLEARED"); // Tell the mobile app that emergency is cleared and sorting/movement is resuming
        if (stateBeforeEmergency == STATE_MOVING) { // Only return to STATE_MOVING if the arm was actually moving before Emergency Stop (prevents fake DONE when stopped during IDLE)
          Serial.println("Emergency Cleared -> Resuming Movement"); // Print confirming message on Serial Monitor
          currentState = STATE_MOVING; // Return to MOVING State to complete the interrupted movement or sorting step
        } else if (stateBeforeEmergency == STATE_FEEDBACK) { // NEW: If Emergency Stop interrupted right at STATE_FEEDBACK, resume STATE_FEEDBACK so DONE/SORT_DONE is sent and flags reset cleanly
          Serial.println("Emergency Cleared -> Completing Pending Feedback"); // NEW: Print confirming message on Serial Monitor
          currentState = STATE_FEEDBACK; // NEW: Return to STATE_FEEDBACK so isSortingTask and returningFromEmergency never stay stuck
        } else { // Otherwise, the robot was already stopped in IDLE before Emergency Stop
          isSortingTask = false; // NEW: Ensure sorting task flag is cleared before returning to IDLE
          isAutoSortingCycle = false; // GRIP-FB: Clear sorting mode flag
          activeBinIndex = -1; // BIN-MON: Clear active bin index when unlocking from stationary state
          gripAbortReason = 0; // GRIP-FB: Clear abort reason
          gripRetryCount = 0; // GRIP-FB: Reset retry counter
          gripContactLocked = false; // GRIP-FB: Reset contact lock
          returningFromEmergency = false; // NEW: Ensure emergency auto-home flag is cleared before returning to IDLE
          homingLiftPending = false; // NEW: Ensure safe homing lift flag is cleared before returning to IDLE
          useCoordinatedMove = false; // AUTO-S3: Clear coordinated move flag when unlocking from stationary state
          if (btDisconnectedDuringEmergency) { // NEW: Reset menu mode cleanly if Bluetooth had disconnected and reconnected during Emergency
            btDisconnectedDuringEmergency = false; // NEW: Clear disconnect flag
            currentMode = MODE_STANDBY; // NEW: Reset mode to STANDBY for a fresh reconnected session
            sendBTMessage("MODE:STANDBY"); // NEW: Sync mobile app with STANDBY mode
          }
          Serial.println("Emergency Cleared -> Returning to IDLE"); // Print confirming message on Serial Monitor
          currentState = deviceConnected ? STATE_IDLE : STATE_WAIT_BT; // Return directly to IDLE (or WAIT_BT if disconnected) without sending a fake DONE
        }
      } else if (millis() - emergencyStartTime >= EMERGENCY_TIMEOUT_MS) { // Check if 1 full minute (60,000ms) has passed with no "CLEAR EMERGENCY" command
        currentSortStep = SORT_NONE; // Cancel the interrupted sorting sequence
        isSortingTask = false; // Reset sorting task flag so it only performs a simple return to HOME
        isAutoSortingCycle = false; // GRIP-FB: Clear sorting mode flag on timeout
        activeBinIndex = -1; // BIN-MON: Cancel pending bin count increment since the interrupted sorting cycle was aborted
        gripAbortReason = 0; // GRIP-FB: Clear abort reason on timeout
        gripRetryCount = 0; // GRIP-FB: Reset retry counter on timeout
        gripContactLocked = false; // GRIP-FB: Reset contact lock on timeout
        pausedSortOnDisconnect = false; // Clear paused sorting flag since emergency timeout cancels the interrupted sorting cycle
        waitingServoSwitch = false; // Reset any leftover servo switch pause before auto-returning HOME
        waitingSortStepDelay = false; // Reset any leftover sorting step pause before auto-returning HOME
        homingLiftPending = false; // NEW: Clear any leftover homing lift flag before deciding timeout recovery action
        useCoordinatedMove = false; // AUTO-S3: Cancel any coordinated move flag on emergency timeout
        newCommandReceived = false; // Clear any leftover command flag
        if (stateBeforeEmergency == STATE_MOVING) { // NEW: Only auto-return HOME if the arm was actually moving when Emergency Stop was triggered
          returningFromEmergency = true; // Ensure arm completes its return to HOME even if Bluetooth disconnected
          startSafeReturnHome(); // NEW: Start two-phase safe homing (lifts Shoulder & Elbow clear before rotating Base to HOME_ANGLES)
          sendBTMessage("EMERGENCY_TIMEOUT"); // Inform the mobile app that 1 minute passed and the arm is returning home
          Serial.println("1-Minute Timeout -> Returning HOME Safely (Lift First)"); // NEW: Print message on Serial Monitor to follow up with safe auto-return
          currentState = STATE_MOVING; // Move to MOVING State so the arm returns HOME smoothly (50ms per degree)
        } else { // NEW: Arm was already stationary (IDLE / FEEDBACK / PARSE_CMD) -> unlock safely without unexpected sudden movement
          returningFromEmergency = false; // NEW: No auto-homing motion needed since arm was stationary
          sendBTMessage("EMERGENCY_TIMEOUT"); // NEW: Inform the mobile app that the 1-minute emergency lock has expired
          if (btDisconnectedDuringEmergency) { // NEW: Reset menu mode cleanly if Bluetooth dropped during Emergency
            btDisconnectedDuringEmergency = false; // NEW: Clear emergency disconnect flag
            currentMode = MODE_STANDBY; // NEW: Reset mode back to STANDBY
            if (deviceConnected) { // NEW: Sync mobile app if currently connected
              sendBTMessage("MODE:STANDBY"); // NEW: Send STANDBY confirmation to mobile app
            }
          }
          Serial.println("1-Minute Timeout (Was Stationary) -> Unlocking without Motion"); // NEW: Print status message on Serial Monitor
          currentState = deviceConnected ? STATE_IDLE : STATE_WAIT_BT; // NEW: Unlock directly to IDLE if connected or WAIT_BT if disconnected
        }
      } else if (newCommandReceived) { // Check if the user tried to send any normal command while still locked in Emergency
        newCommandReceived = false; // Ignore the command and clear the flag
        sendBTMessage("LOCKED:SEND CLEAR"); // Remind the mobile app that the robot is locked in emergency mode
        Serial.println("Command Blocked -> Robot is in STATE_EMERGENCY"); // Print notice on Serial Monitor
      }
      break;  // The work in this case is done, move out of the switch and check the condition of other cases if you are going to jump into them

    // Fallback Safety Case
    default:  // a default state incase currentState took any wrong value out of its known values
      currentState = STATE_WAIT_BT;  // return it to the waiting for Bluetooth connection state
      break;   // The work in this case is done, move out of the switch and check the condition of other cases if you are going to jump into them
  }
}


// Controlling Servo Motors through 8 Functions


// Function 1: To Convert Angle (0-180) To PCA9685 Pulse Ticks (because PCA9685 doesn't understand normal servo angles, it only understands the language of "Pulses")
int angleToPulse(int angle) {  // This function returns integer value of the number of "TICKS" when it finishes , and it only needs to enter the required "angle" number as Parameter
  int safeAngle = constrain(angle, 0, 180); // it limits the value of the "safeAngle" between MIN number which is "0" and MAX number which is "180"  (if 200? > 180 ; if -10? > 0) to protect the servo from breaking its limits
  int pulse = map(safeAngle, 0, 180, SERVO_MIN_TICK, SERVO_MAX_TICK); // Linear Ratio and Proportion to change the angle range from the (0 to 180) range to TICKS range (120 to 510)
  return pulse; // Sends the final Tick Result to the spot the function got called in 
}


// Function 2: Initialize PCA9685 Driver Hardware (Servos wake up gently later in STATE_INIT_SERVOS)
void setupPCA9685() {  // This function won't return any value 
  Wire.begin(21, 22);  // Turning on the I2C Connection and pinout it to GPIO21 (FOR SDA) and GPIO22 (FOR SCL)
  Wire.beginTransmission(PCA9685_ADDR); // Start an I2C test transmission to check if the PCA9685 chip responds at address 0x40
  if (Wire.endTransmission() == 0) { // If endTransmission() returns 0, the PCA9685 acknowledged and is physically wired
    pcaConnected = true; // Set flag to true so the code knows PCA9685 hardware is available
    pwm.begin();  // Turning on the PCA9685 To make it ready to receive orders
    pwm.setPWMFreq(SERVO_FREQ); // Setting the Frequency of the out Pulses from the PCA9685 TO 50 HZ (THE VALUE OF THE CONSTANT NAMED SERVO_FREQ)
    // Clear all 6 servo channels to OFF (no pulse) before STATE_INIT_SERVOS wakes them up one by one
    for (int i = 0; i < NUM_SERVO; i++) {
      pwm.setPWM(i, 0, 4096); // Set channel completely OFF so servos do not all jump together at startup
    }
    Serial.println("PCA9685 Connected & Frequency Set (50Hz)."); // Print confirmation on Serial Monitor
  } else { // Runs if no PCA9685 device responded on the I2C bus
    pcaConnected = false; // Set flag to false so the ESP32-S skips I2C PWM calls and runs in simulation mode
    Serial.println("Note: PCA9685 not detected on I2C (Running in Simulation Mode)."); // Print notice on Serial Monitor that ESP32-S is running standalone without PCA9685 hardware
  }
}

// Function 3: Smooth Servo Movement (Supports BOTH Sequential & Coordinated Proportional Single-Servo Stepping)
bool updateServoSmooth() {  // Returns either True or false depending on if the all the Servo Motors reached their promised Spot or not
  if (!useCoordinatedMove && waitingServoSwitch) { // Check if we are currently in the stability pause between finishing one servo and starting the next servo (only in sequential mode)
    if (millis() - lastServoSwitchTime < SERVO_SWITCH_DELAY) { // Wait until SERVO_SWITCH_DELAY ms has passed without blocking the loop
      return false; // Still waiting for the robotic arm to stabilize before moving the next servo
    }
    waitingServoSwitch = false; // Stability pause finished, allow the next servo to begin moving
  }

  if (millis() - lastServoMoveTime < SERVO_STEP_INTERVAL) {   // Equivalent to delay(50) but without stopping the ESP32-S or the code from flowing
    return false;
  }
  lastServoMoveTime = millis();  // if 50 ms really passed , we count another new 50 ms for the next movement

  // AUTO-S3: Coordinated Proportional Stepping -> Moves ONLY ONE servo by 1 degree every 50ms (safe power),
  // but always picks the servo that is furthest behind in percentage so Shoulder, Elbow, and Wrist arrive together in a straight line!
  if (useCoordinatedMove) {
    int bestServo = -1;       // Will store the index of the single servo that is most behind its teammates
    float minProgress = 2.0f; // Start above 1.0 (100%) so the first servo needing movement is always chosen

    for (int i = 0; i < NUM_SERVO; i++) { // Check all 6 servos to see which ones haven't reached their target yet
      if (currentAngle[i] != targetAngle[i]) { // Only consider servos that still have steps left to move
        int totalSpan = abs(targetAngle[i] - moveStartAngle[i]); // Total degrees this servo was asked to travel
        float progress = 0.0f; // Default progress if totalSpan is 0
        if (totalSpan > 0) {
          int doneSteps = abs(currentAngle[i] - moveStartAngle[i]); // How many degrees this servo already moved
          progress = (float)doneSteps / (float)totalSpan;           // Completion ratio from 0.0 (0%) to 1.0 (100%)
        }
        if (progress < minProgress) { // If this servo is behind the others, pick it to take the next 1-degree step
          minProgress = progress;
          bestServo = i;
        }
      }
    }

    if (bestServo != -1) { // A servo was found -> move ONLY this single servo by 1 degree toward its target
      if (currentAngle[bestServo] < targetAngle[bestServo]) {
        currentAngle[bestServo]++; // Increase by 1 degree
      } else {
        currentAngle[bestServo]--; // Decrease by 1 degree
      }
      if (pcaConnected) { // Only send I2C PWM command if the PCA9685 board is actually connected
        int safeJointAngle = constrain(currentAngle[bestServo], SERVO_MIN_ANGLE[bestServo], SERVO_MAX_ANGLE[bestServo]); // Enforce mechanical limits
        pwm.setPWM(bestServo, 0, angleToPulse(safeJointAngle)); // Send the 1-degree step to PCA9685
      }
      return false; // Servos are still moving together toward the destination
    } else {
      useCoordinatedMove = false; // All servos reached their targets together! Switch back to normal sequential mode
      return true; // Coordinated move finished!
    }
  }

  // Standard Sequential Mode (Original code preserved verbatim)
  bool allReached = true;  // initially assuming that all the servos reached their required spot

  for (int i = 0; i < NUM_SERVO; i++) {  // Repeat the Order for each of the 6 Servos
    if (currentAngle[i] < targetAngle[i]) {  // Checking if the current angle for each servo is less than the required or not
      currentAngle[i]++;  // if the current is less than the required, we increase the current angle by 1
      if (pcaConnected) { // Only send I2C PWM command if the PCA9685 board is actually connected
        int safeJointAngle = constrain(currentAngle[i], SERVO_MIN_ANGLE[i], SERVO_MAX_ANGLE[i]); // NEW: Enforce per-joint mechanical limits as a final hardware safety net before sending PWM
        pwm.setPWM(i, 0, angleToPulse(safeJointAngle));  // NEW: Sending the mechanically constrained angle value to the Driver
      }
      allReached = false;  // The indicitor which tell that the Servos still didn't Finish Their Movement
      if (SERVO_SWITCH_DELAY > 0 && currentAngle[i] == targetAngle[i]) { // Check if this servo just reached its target angle and a switch delay is enabled
        for (int j = i + 1; j < NUM_SERVO; j++) { // Check all remaining servos after this one to see if another servo still needs to move
          if (currentAngle[j] != targetAngle[j]) { // If another servo still needs to move, trigger the stability pause before switching to it
            waitingServoSwitch = true; // Activate the stability pause flag between servos
            lastServoSwitchTime = millis(); // Record the exact time in ms when this servo finished moving
            break; // Stop checking remaining servos since we already know another servo is waiting
          }
        }
      }
      break; // Exit the loop immediately so ONLY ONE servo moves at any given moment
    } else if (currentAngle[i] > targetAngle[i]) {  // if the current isn't less than the required, we Check if the current angle for each servo is less than the required or not
      currentAngle[i]--; // if the current is higher than the required, we reduce the current angle by 1
      if (pcaConnected) { // Only send I2C PWM command if the PCA9685 board is actually connected
        int safeJointAngle = constrain(currentAngle[i], SERVO_MIN_ANGLE[i], SERVO_MAX_ANGLE[i]); // NEW: Enforce per-joint mechanical limits as a final hardware safety net before sending PWM
        pwm.setPWM(i, 0, angleToPulse(safeJointAngle)); // NEW: Sending the mechanically constrained angle value to the Driver
      }
      allReached = false;  // The indicitor which tell that the Servos still didn't Finish Their Movement
      if (SERVO_SWITCH_DELAY > 0 && currentAngle[i] == targetAngle[i]) { // Check if this servo just reached its target angle and a switch delay is enabled
        for (int j = i + 1; j < NUM_SERVO; j++) { // Check all remaining servos after this one to see if another servo still needs to move
          if (currentAngle[j] != targetAngle[j]) { // If another servo still needs to move, trigger the stability pause before switching to it
            waitingServoSwitch = true; // Activate the stability pause flag between servos
            lastServoSwitchTime = millis(); // Record the exact time in ms when this servo finished moving
            break; // Stop checking remaining servos since we already know another servo is waiting
          }
        }
      }
      break; // Exit the loop immediately so ONLY ONE servo moves at any given moment
    }
  }
  return allReached; // At the end if none of the motors moved which indicates (current angle = target angle) for all the Servos , we send "true" so FSM Cycle ends
}

// Function 4: Non-Blocking Sequential Servo Wakeup at Startup (500ms per servo using millis)
bool wakeupServosNonBlocking() { // Returns true only after all 6 servos have been energized one by one
  if (millis() - lastServoWakeupTime < SERVO_WAKEUP_INTERVAL) { // Wait until 500ms has passed since the last servo wakeup without blocking the loop
    return false; // Not yet time for the next servo
  }
  lastServoWakeupTime = millis(); // Record the current time in ms for the next 500ms interval

  if (wakeupServoIndex < NUM_SERVO) { // Check if there are still servos left to wake up (from index 0 to 5)
    int servoCh = WAKEUP_ORDER[wakeupServoIndex]; // NEW: Select the next servo channel using the safe physical wakeup order (lifts Shoulder/Elbow before Base rotates)
    if (pcaConnected) { // Only send I2C PWM signal if PCA9685 board is physically connected
      int startPulse = angleToPulse(constrain(currentAngle[servoCh], SERVO_MIN_ANGLE[servoCh], SERVO_MAX_ANGLE[servoCh])); // NEW: Convert constrained initial HOME angle of this servo to pulse ticks
      pwm.setPWM(servoCh, 0, startPulse); // NEW: Energize ONLY this single servo gently in safe physical order
    }
    Serial.print("Gently Woke Up Servo #"); // Print progress on Serial Monitor
    Serial.println(servoCh); // NEW: Print the actual servo channel woken up in safe order
    wakeupServoIndex++; // Move counter to the next servo for the next 500ms cycle
    return false; // Still waking up servos (gives the last servo 500ms to settle too)
  }

  return true; // All 6 servos are awake and settled; ready to move to STATE_WAIT_BT
}


// Function 5: Helper to Copy a 6-Servo Angle Array into targetAngle[]
void setTargetAnglesFromArray(const int angles[]) { // Copies a preset posture (HOME or BIN) into the active targetAngle array
  useCoordinatedMove = false; // AUTO-S3: Standard preset moves use normal sequential mode
  for (int i = 0; i < NUM_SERVO; i++) { // Repeat for each of the 6 servos
    targetAngle[i] = constrain(angles[i], SERVO_MIN_ANGLE[i], SERVO_MAX_ANGLE[i]); // NEW: Constrain each joint's preset target angle within its safe mechanical limits
  }
}

// AUTO-S3 Function 6: Helper to Start a Coordinated Proportional Move (Used for Pre-Pick Descent & 4cm Forward Advance)
void startCoordinatedMove(const int destAngles[]) { // Records starting angles and loads targets so all active joints finish moving together
  waitingServoSwitch = false; // No inter-servo pauses during smooth coordinated glide
  for (int i = 0; i < NUM_SERVO; i++) { // Repeat for each of the 6 servos
    moveStartAngle[i] = currentAngle[i]; // Save where this servo started so we can compute its progress percentage
    targetAngle[i] = constrain(destAngles[i], SERVO_MIN_ANGLE[i], SERVO_MAX_ANGLE[i]); // Set constrained destination angle
  }
  useCoordinatedMove = true; // Enable coordinated proportional 1-servo-at-a-time stepping inside updateServoSmooth()
}


// NEW: Function 7: Safe Two-Phase Return to HOME (Lifts Shoulder & Elbow clear before rotating Base)
void startSafeReturnHome() { // NEW: Prevents Base from rotating into bin walls or platform obstacles while the arm is lowered
  useCoordinatedMove = false; // AUTO-S3: Safe homing uses normal sequential mode
  if (currentAngle[0] != HOME_ANGLES[0] && (currentAngle[1] != LIFT_SHOULDER_ANGLE || currentAngle[2] != LIFT_ELBOW_ANGLE)) { // NEW: Only require lift-first phase if Base needs to rotate and arm is not already at safe lift height
    homingLiftPending = true; // NEW: Raise flag so STATE_MOVING transitions to HOME_ANGLES after the vertical lift finishes
    for (int i = 0; i < NUM_SERVO; i++) { // NEW: Keep Base, Wrists, and Gripper holding their current angles during the lift phase
      targetAngle[i] = currentAngle[i]; // NEW: Prevent Base or other joints from moving until Shoulder & Elbow clear obstacles
    }
    targetAngle[1] = constrain(LIFT_SHOULDER_ANGLE, SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]); // NEW: Lift Shoulder to safe clearance height first
    targetAngle[2] = constrain(LIFT_ELBOW_ANGLE, SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);    // NEW: Lift Elbow to safe clearance height first
    Serial.println("Safe Home Started -> Lifting Shoulder & Elbow Clear First..."); // NEW: Print safe homing lift status on Serial Monitor
  } else { // NEW: Base does not need to rotate or arm is already lifted -> safe to move directly to HOME_ANGLES
    homingLiftPending = false; // NEW: No pre-lift phase needed
    setTargetAnglesFromArray(HOME_ANGLES); // NEW: Move smoothly directly to HOME_ANGLES
  }
}


// Function 8: Sorting Sequence Controller (Handles Manual Sorting, Automatic AI Sorting & Gripper Pushbutton Feedback)
bool updateSortingSequence() { // Advances through Approach/Descend -> Grab -> Lift -> Move to Bin -> Release -> Lift Clear -> Return Home; returns true when full cycle finishes

  // GRIP-FB Real-Time Check 1: During SORT_GRAB, stop closing dynamically as soon as BOTH pushbuttons confirm contact (+ calibrated extra squeeze)
  if (GRIP_ENABLE_FEEDBACK && currentSortStep == SORT_GRAB && !gripContactLocked) {
    if (areBothGripButtonsPressed()) { // Both left & right gripper pushbuttons are touching the object!
      if (gripContactStartTime == 0) {
        gripContactStartTime = millis(); // Start contact debounce timer
      } else if (millis() - gripContactStartTime >= GRIP_CONTACT_DEBOUNCE_MS) {
        gripContactLocked = true; // Solid contact confirmed -> prevent gear stall!

        // Direction-independent tightening: works whether closing increases angle (30->110) or decreases it (110->30)
        int closeDir = (GRIPPER_CLOSE_ANGLE >= GRIPPER_OPEN_ANGLE) ? 1 : -1;
        int extraDeg = GRIP_BASE_EXTRA_SQUEEZE + (gripRetryCount * GRIP_RETRY_SQUEEZE_STEP); // Tighter squeeze on retries!
        int stopAngle = currentAngle[5] + (closeDir * extraDeg);

        // Constrain stopAngle safely within Open..Close bounds AND per-joint mechanical limits
        int minGrip = (GRIPPER_OPEN_ANGLE < GRIPPER_CLOSE_ANGLE) ? GRIPPER_OPEN_ANGLE : GRIPPER_CLOSE_ANGLE;
        int maxGrip = (GRIPPER_OPEN_ANGLE > GRIPPER_CLOSE_ANGLE) ? GRIPPER_OPEN_ANGLE : GRIPPER_CLOSE_ANGLE;
        stopAngle = constrain(stopAngle, minGrip, maxGrip);
        stopAngle = constrain(stopAngle, SERVO_MIN_ANGLE[5], SERVO_MAX_ANGLE[5]);

        targetAngle[5] = stopAngle; // Stop gripper gently right here instead of crushing to full close!
        Serial.print("GRIP-FB: Contact detected at ");
        Serial.print(currentAngle[5]);
        Serial.print(" deg -> Applying +");
        Serial.print(extraDeg);
        Serial.print(" deg squeeze -> Target = ");
        Serial.println(stopAngle);
      }
    } else {
      gripContactStartTime = 0; // Reset debounce timer if either button is not pressed yet
    }
  }

  // GRIP-FB Real-Time Check 2: While carrying the object (SORT_LIFT or SORT_TO_BIN), watch pushbuttons continuously for slip/drop!
  if (GRIP_ENABLE_FEEDBACK && (currentSortStep == SORT_LIFT || currentSortStep == SORT_TO_BIN)) {
    if (!areBothGripButtonsPressed()) { // At least one pushbutton lost contact -> possible slip/drop!
      if (gripDropStartTime == 0) {
        gripDropStartTime = millis(); // Start anti-vibration drop debounce timer
      } else if (millis() - gripDropStartTime >= GRIP_DROP_DEBOUNCE_MS) {
        gripDropStartTime = 0; // Confirmed real slip/drop!
        bool canRetryHere = (currentSortStep == SORT_LIFT) || (RETRY_ON_TRANSIT_DROP && currentSortStep == SORT_TO_BIN);
        if (canRetryHere && gripRetryCount < MAX_GRIP_RETRIES) {
          startGripRetrySequence(); // Go back to pick the same object again with a tighter grip!
        } else {
          Serial.println("GRIP-FB: Object dropped during transit or max retries reached -> Aborting safely!");
          startGripAbortSequence(2); // Reason 2 = OBJECT_DROPPED (returns HOME without incrementing bin counter)
        }
        return false; // Keep FSM in STATE_MOVING to execute the retry or safe abort
      }
    } else {
      gripDropStartTime = 0; // Both buttons still pressed firmly -> reset drop timer
    }
  }

  bool stepReached = updateServoSmooth(); // Move servos 1 degree every 50ms toward the current sorting step's target angles

  if (!stepReached) { // Check if the servos are still moving toward the current step's destination
    return false; // Keep running the current step until all 6 joints reach their target angles
  }

  // Wait SORT_STEP_DELAY between sorting steps for mechanical stability before starting the next step
  if (currentSortStep != SORT_RETURN_HOME && currentSortStep != SORT_NONE && SORT_STEP_DELAY > 0) { // Apply inter-step stability pause after each intermediate sorting step
    if (!waitingSortStepDelay) { // Check if the stability pause timer has not started yet for this completed step
      waitingSortStepDelay = true; // Raise flag indicating we are currently waiting between two sorting steps
      sortStepDelayStartTime = millis(); // Record the exact time in ms when the current sorting step finished
      return false; // Keep the FSM in STATE_MOVING during the stability pause
    }
    if (millis() - sortStepDelayStartTime < SORT_STEP_DELAY) { // Wait until SORT_STEP_DELAY ms has passed without blocking Bluetooth or Emergency Stop
      return false; // Still waiting for the robotic arm and gripper to stabilize
    }
    waitingSortStepDelay = false; // Stability pause finished, allow transition to the next sorting step
  }

  // If stepReached is true, the current sorting step has completed -> transition to the next step!
  switch (currentSortStep) {

    // ---------- MANUAL SORTING PRE-STEPS ----------
    case SORT_PREPARE_OPEN: // Pre-Step finished (Gripper opened in place) -> Lift clear if needed, then move safely to Pick Platform (HOME)
      if (currentAngle[0] != HOME_ANGLES[0] && (currentAngle[1] != LIFT_SHOULDER_ANGLE || currentAngle[2] != LIFT_ELBOW_ANGLE)) { // NEW: Lift Shoulder & Elbow before rotating Base if arm is lowered away from HOME
        Serial.println("Pre-Step Done (Gripper Opened) -> Lifting Arm Clear Before Moving to HOME..."); // NEW: Log safe pre-lift step on Serial Monitor
        currentSortStep = SORT_PREPARE_LIFT; // NEW: Advance to lifting Shoulder & Elbow clear before Base rotates
        for (int i = 0; i < NUM_SERVO; i++) { // NEW: Hold all non-lifting joints at their current angles during the lift
          targetAngle[i] = currentAngle[i]; // NEW: Keep Base and Wrists stationary while lifting
        }
        targetAngle[1] = LIFT_SHOULDER_ANGLE; // NEW: Raise Shoulder to safe clearance height
        targetAngle[2] = LIFT_ELBOW_ANGLE;    // NEW: Adjust Elbow to safe clearance height
      } else { // NEW: Base is already aligned or arm is already lifted -> safe to go straight to HOME_ANGLES
        Serial.println("Pre-Step Done (Gripper Opened) -> Moving to Pick Platform (HOME)...");
        currentSortStep = SORT_PREPARE_HOME; // Advance to positioning the arm at HOME_ANGLES
        setTargetAnglesFromArray(HOME_ANGLES); // Move arm to safe HOME posture above pick platform with gripper open
      }
      return false; // Sequence is not finished yet

    case SORT_PREPARE_LIFT: // NEW: Pre-Step finished (Arm lifted clear of obstacles) -> Now rotate Base and move safely to HOME_ANGLES
      Serial.println("Pre-Step Done (Lifted Clear) -> Moving to Pick Platform (HOME)..."); // NEW: Log transition to HOME hover posture
      currentSortStep = SORT_PREPARE_HOME; // NEW: Advance to aligning the arm at safe HOME hover posture
      setTargetAnglesFromArray(HOME_ANGLES); // NEW: Rotate Base while lifted and settle at HOME_ANGLES with gripper open
      return false; // NEW: Sequence is not finished yet

    case SORT_PREPARE_HOME: // Pre-Step finished (Arm aligned at safe HOME hover) -> Descend to Pick Object
      Serial.println("Pre-Step Done (At HOME Hover) -> Descending to Pick Object..."); // NEW: Log descent from HOME hover down to object height
      currentSortStep = SORT_DESCEND_TO_PICK; // NEW: Advance to lowering arm to PICK_ANGLES around the object
      setTargetAnglesFromArray(PICK_ANGLES); // NEW: Lower Shoulder & Elbow from HOME hover down to PICK_ANGLES with gripper open
      return false; // NEW: Sequence is not finished yet

    case SORT_DESCEND_TO_PICK: // NEW: Arm lowered cleanly around the object on the pick platform -> Start Grabbing
      Serial.println("Descended to Pick Platform -> Step 1/6: Grabbing Object..."); // NEW: Log start of gripper close step
      currentSortStep = SORT_GRAB; // NEW: Advance to closing gripper fingers on the object
      gripContactLocked = false;   // GRIP-FB: Arm tactile contact detector before closing
      gripContactStartTime = 0;    // GRIP-FB: Reset contact debounce timer
      targetAngle[5] = GRIPPER_CLOSE_ANGLE; // NEW: Close gripper fingers toward the object (will stop early when both buttons press!)
      return false; // NEW: Sequence is not finished yet

    // ---------- AUTO-S3: AUTOMATIC AI SORTING APPROACH STEPS ----------
    case SORT_AUTO_CLOSE_GRIP: // AUTO-S3 Step A1 finished (Gripper closed compactly) -> Lift clear if needed, else rotate Base
      if (currentAngle[1] != LIFT_SHOULDER_ANGLE || currentAngle[2] != LIFT_ELBOW_ANGLE) { // Lift Shoulder & Elbow first so Base never hits phone stand or electronics
        Serial.println("Auto Step A1 Done (Gripper Closed) -> Step A2: Lifting Arm Clear...");
        currentSortStep = SORT_AUTO_LIFT_SAFE; // Advance to lifting arm to safe height
        for (int i = 0; i < NUM_SERVO; i++) { // Hold Base, Wrists, and Closed Gripper stationary while lifting
          targetAngle[i] = currentAngle[i];
        }
        targetAngle[1] = constrain(LIFT_SHOULDER_ANGLE, SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]); // Lift Shoulder safely
        targetAngle[2] = constrain(LIFT_ELBOW_ANGLE, SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);    // Lift Elbow safely
      } else { // Arm is already at safe lift height -> skip straight to aligning Base toward (X, Y)
        Serial.println("Auto Step A1 Done (Already Lifted) -> Step A3: Rotating Base Toward Object...");
        currentSortStep = SORT_AUTO_ALIGN_BASE;
        for (int i = 0; i < NUM_SERVO; i++) { // Keep Shoulder, Elbow, and Closed Gripper steady while rotating Base
          targetAngle[i] = currentAngle[i];
        }
        targetAngle[0] = autoPrePickAngles[0]; // Aim Base directly toward object (X, Y)
        targetAngle[3] = autoPrePickAngles[3]; // Keep Wrist Roll flat
        targetAngle[4] = autoPrePickAngles[4]; // Pre-align Wrist Pitch
      }
      return false; // Sequence is not finished yet

    case SORT_AUTO_LIFT_SAFE: // AUTO-S3 Step A2 finished (Arm lifted clear) -> Now rotate Base safely toward object (X, Y)
      Serial.println("Auto Step A2 Done (Lifted Clear) -> Step A3: Rotating Base Toward Object...");
      currentSortStep = SORT_AUTO_ALIGN_BASE; // Advance to aiming Base toward object
      for (int i = 0; i < NUM_SERVO; i++) { // Keep Shoulder & Elbow lifted and Gripper closed while rotating Base
        targetAngle[i] = currentAngle[i];
      }
      targetAngle[0] = autoPrePickAngles[0]; // Rotate Base toward object (X, Y)
      targetAngle[3] = autoPrePickAngles[3]; // Keep Wrist Roll flat
      targetAngle[4] = autoPrePickAngles[4]; // Pre-align Wrist Pitch
      return false; // Sequence is not finished yet

    case SORT_AUTO_ALIGN_BASE: // AUTO-S3 Step A3 finished (Arm aimed at object) -> Descend smoothly to Pre-Pick (4cm before object)
      Serial.println("Auto Step A3 Done (Base Aligned) -> Step A4: Descending to Pre-Pick (4cm before object)...");
      currentSortStep = SORT_AUTO_TO_PRE_PICK; // Advance to coordinated descent to Pre-Pick posture
      startCoordinatedMove(autoPrePickAngles); // Move Shoulder, Elbow, and Wrist together smoothly (1 servo at a time) to (R_pre, Z_PICK) with Gripper Closed
      return false; // Sequence is not finished yet

    case SORT_AUTO_TO_PRE_PICK: // AUTO-S3 Step A4 finished (At Pre-Pick) -> Open Gripper wide before advancing around the object
      Serial.println("Auto Step A4 Done (At Pre-Pick) -> Step A5: Opening Gripper...");
      currentSortStep = SORT_AUTO_OPEN_GRIP; // Advance to opening gripper in place
      for (int i = 0; i < NUM_SERVO; i++) { // Hold arm completely steady at Pre-Pick posture
        targetAngle[i] = currentAngle[i];
      }
      targetAngle[5] = GRIPPER_OPEN_ANGLE; // Open gripper fingers all the way
      return false; // Sequence is not finished yet

    case SORT_AUTO_OPEN_GRIP: // AUTO-S3 Step A5 finished (Gripper Open) -> Glide forward 4cm horizontally so object enters center of Gripper
      Serial.println("Auto Step A5 Done (Gripper Open) -> Step A6: Advancing 4cm Forward Around Object...");
      currentSortStep = SORT_AUTO_ADVANCE_TO_PICK; // Advance to coordinated forward glide
      startCoordinatedMove(autoPickAngles); // Glide smoothly from R_pre to R_obj at fixed height Z_PICK (1.5cm)
      return false; // Sequence is not finished yet

    case SORT_AUTO_ADVANCE_TO_PICK: // AUTO-S3 Step A6 finished (Object centered inside open Gripper) -> Hand off to shared SORT_GRAB!
      Serial.println("Auto Step A6 Done (At Object) -> Step 1/6: Grabbing Object...");
      currentSortStep = SORT_GRAB; // Hand off to the exact same sorting pipeline used by Manual Sorting!
      gripContactLocked = false;   // GRIP-FB: Arm tactile contact detector before closing
      gripContactStartTime = 0;    // GRIP-FB: Reset contact debounce timer
      targetAngle[5] = GRIPPER_CLOSE_ANGLE; // Close gripper fingers toward the object (will stop early when both buttons press!)
      return false; // Sequence is not finished yet

    // ---------- SHARED SORTING STEPS (Used by BOTH Manual Sorting & Automatic Sorting) ----------
    case SORT_GRAB: // Step 1 finished (Gripper closed) -> Verify object was actually caught before lifting!
      if (GRIP_ENABLE_FEEDBACK && !gripContactLocked && !areBothGripButtonsPressed()) { // GRIP-FB: Closed completely with NO object detected!
        Serial.println("GRIP-FB: Gripper closed fully with NO object detected -> Aborting safely (GRIP_MISSED)!");
        startGripAbortSequence(1); // Reason 1 = GRIP_MISSED (opens gripper, lifts, returns HOME without incrementing bin count)
        return false;
      }
      Serial.println("Sort Step 1/6 Done (Grabbed) -> Step 2/6: Lifting Object...");
      currentSortStep = SORT_LIFT; // Advance sub-state to lifting
      gripDropStartTime = 0;       // GRIP-FB: Start fresh slip/drop monitoring during lift
      targetAngle[1] = LIFT_SHOULDER_ANGLE; // Raise Shoulder to safe clearance height
      targetAngle[2] = LIFT_ELBOW_ANGLE;    // Adjust Elbow to safe clearance height
      return false; // Sequence is not finished yet

    case SORT_LIFT: // Step 2 finished (Object lifted clear of platform) -> Start Step 3 (Move Above Target Bin)
      Serial.println("Sort Step 2/6 Done (Lifted) -> Step 3/6: Moving to Target Bin...");
      currentSortStep = SORT_TO_BIN; // Advance sub-state to moving toward the selected bin
      for (int i = 0; i < NUM_SERVO - 1; i++) { // GRIP-FB: Load ONLY joints 0..4 from activeBinAngles so we NEVER crush the gripper past its held angle!
        targetAngle[i] = activeBinAngles[i];
      }
      targetAngle[5] = currentAngle[5]; // GRIP-FB: Keep gripper holding its exact calibrated squeeze angle during transport to bin
      return false; // Sequence is not finished yet

    case SORT_TO_BIN: // Step 3 finished (Arm positioned directly over target bin) -> Start Step 4 (Open Gripper)
      Serial.println("Sort Step 3/6 Done (At Bin) -> Step 4/6: Releasing Object...");
      currentSortStep = SORT_RELEASE; // Advance sub-state to releasing the object
      targetAngle[5] = GRIPPER_OPEN_ANGLE; // Open the gripper fingers so the object drops into the bin
      return false; // Sequence is not finished yet

    case SORT_RELEASE: // Step 4 finished (Object dropped into bin) -> Update Bin Memory Counter & Start Step 5 (Lift Arm Clear of Bin Walls)
      if (activeBinIndex >= 0 && activeBinIndex < NUM_BINS) { // BIN-MON: Increment and save the target bin's counter right after the object drops
        binCount[activeBinIndex]++;         // BIN-MON: Add 1 item to this bin's counter
        emptyStreak[activeBinIndex] = 0;    // BIN-MON: Reset empty streak since we just placed an item in this bin
        saveBinCount(activeBinIndex);       // BIN-MON: Save updated counter permanently to ESP32 Flash memory
        sendBinCountsBT();                  // BIN-MON: Notify Mobile App immediately with updated "BINS:c1,c2,c3"
        Serial.print("BIN-MON: Bin ");
        Serial.print(activeBinIndex + 1);
        Serial.print(" count incremented & saved -> ");
        Serial.println(binCount[activeBinIndex]);
        activeBinIndex = -1;                // BIN-MON: Clear active bin index so it can never be counted twice
      }
      Serial.println("Sort Step 4/6 Done (Released) -> Step 5/6: Lifting Arm Clear of Bin...");
      currentSortStep = SORT_LIFT_AFTER_RELEASE; // Advance sub-state to lifting vertically before rotating Base
      targetAngle[1] = LIFT_SHOULDER_ANGLE; // Raise Shoulder clear of the bin walls before Base rotates back
      targetAngle[2] = LIFT_ELBOW_ANGLE;    // Adjust Elbow to safe clearance height before Base rotates back
      return false; // Sequence is not finished yet

    case SORT_ABORT_OPEN_GRIP: // GRIP-FB: Abort step finished opening gripper -> Lift arm clear before rotating back to HOME
      Serial.println("GRIP-FB Abort (Gripper Opened) -> Lifting Clear Before Returning HOME...");
      currentSortStep = SORT_LIFT_AFTER_RELEASE; // Reuse existing safe lift-then-home steps!
      for (int i = 0; i < NUM_SERVO; i++) { // Keep Base & Wrists holding current angles while lifting
        targetAngle[i] = currentAngle[i];
      }
      targetAngle[1] = LIFT_SHOULDER_ANGLE; // Lift Shoulder clear
      targetAngle[2] = LIFT_ELBOW_ANGLE;    // Lift Elbow clear
      return false;

    case SORT_LIFT_AFTER_RELEASE: // Step 5 finished (Arm lifted safely clear of all bins) -> Start Step 6 (Return to Safe HOME)
      Serial.println("Sort Step 5/6 Done (Lifted Clear) -> Step 6/6: Returning HOME...");
      currentSortStep = SORT_RETURN_HOME; // Advance sub-state to returning back to ready position
      setTargetAnglesFromArray(HOME_ANGLES); // Set target angles back to HOME_ANGLES above the blue pick platform
      return false; // Sequence is not finished yet

    case SORT_RETURN_HOME: // Step 6 finished (Arm is back at HOME_ANGLES) -> Entire Sorting Mission Complete!
      Serial.println("Sort Step 6/6 Done -> Sorting Cycle Finished!");
      currentSortStep = SORT_NONE; // Reset sorting sub-state back to none
      return true; // Return true to tell STATE_MOVING the whole sorting cycle is complete!

    default: // Safety fallback
      currentSortStep = SORT_NONE;
      return true;
  }
}


// Bluetooth Classic , LED & Command Parser through 6 Functions

// Function 1: Initialize Bluetooth Classic (SPP) Server
void setupBT() {  // Function for setup returns nothing
  SerialBT.begin(BT_DEVICE_NAME); // Turn on Bluetooth Classic (SPP) in ESP32-S and give it a name (the one above in the constants "SFRA_ESP")
  isBtStarted = true; // Raise flag so loop() starts checking connection state and reading incoming Bluetooth Classic data
  Serial.println("Bluetooth Classic Ready -> Device Name: " BT_DEVICE_NAME); // Print confirmation message on Serial Monitor
}

// Function 2: Non-Blocking Read & Priority Handling for Incoming Bluetooth Classic Data
void readBTData() {  // Function to read incoming text from the mobile app without stopping the loop
  if (!deviceConnected) { // If mobile app is not connected, clear any partial buffered text
    btRxBuffer = ""; // Reset buffer so leftover characters never corrupt the next connection
    btRxOverflow = false; // NEW: Reset overflow flag when disconnected so next connection starts clean
    return; // Exit early since no client is connected
  }

  bool commandReady = false; // Flag that becomes true once a full command is received (by newline or short silence timeout)

  while (SerialBT.available()) { // Keep reading as long as there are unread characters waiting from the mobile app
    char c = SerialBT.read(); // Read a single incoming character from Bluetooth Classic
    if (c == '\n' || c == '\r') { // Check if the received character is a newline or carriage return ending the message
      if (btRxBuffer.length() > 0 || btRxOverflow) { // NEW: Finish command when text was collected OR an overflow occurred before the newline
        commandReady = true; // Mark the command as complete
        break; // Exit loop immediately so the FSM handles one command per cycle
      }
    } else if (c >= 32 && c <= 126) { // Only accept printable ASCII text (ignore non-printable control bytes)
      if (btRxBuffer.length() < 63) { // Keep buffer length under 64 bytes to protect memory from oversized messages
        btRxBuffer += c; // Append the valid character to the temporary buffer
      } else { // NEW: Incoming command exceeded 63 bytes -> mark overflow instead of silently truncating angles
        btRxOverflow = true; // NEW: Flag oversized command so it gets rejected cleanly once stream ends
      }
      lastBtCharTime = millis(); // Record the arrival time of this character for timeout detection
    }
  }

  // Fallback for mobile apps that send commands without '\r' or '\n': finish the command after BT_RX_TIMEOUT (150ms)
  if (!commandReady && (btRxBuffer.length() > 0 || btRxOverflow) && (millis() - lastBtCharTime >= BT_RX_TIMEOUT)) { // NEW: Flush both normal and overflowed messages after silence timeout
    commandReady = true; // Mark the collected text as a complete command
  }

  if (commandReady) { // Handle the completed command with the same priority order (Emergency -> Clear -> Normal)
    if (btRxOverflow) { // NEW: Reject oversized commands completely instead of executing a silently truncated string
      btRxBuffer = ""; // NEW: Discard truncated buffer contents
      btRxOverflow = false; // NEW: Clear overflow flag for the next command
      sendBTMessage("ERROR, Cmd Too Long"); // NEW: Inform mobile app that the command exceeded the 63-character limit
      Serial.println("Error: Bluetooth Command Exceeded 63 Bytes -> Rejected"); // NEW: Log overflow rejection on Serial Monitor
      return; // NEW: Stop processing this corrupted/oversized message
    }

    String rxValue = btRxBuffer; // Copy the collected command into local variable "rxValue"
    btRxBuffer = ""; // Clear the buffer immediately so it is ready for the next incoming command
    rxValue.trim(); // Remove any leading/trailing spaces

    if (rxValue.length() > 0) { // Only process non-empty text
      if (rxValue.equalsIgnoreCase("E") || rxValue.equalsIgnoreCase("STOP")) {  // Priority Check: Raise Emergency Stop flag immediately if 'E' or 'STOP' is received
        emergencyStopFlag = true; // Priority flag handled immediately at the top of loop()
        clearEmergencyFlag = false; // still not RECEIVED the clear emergency order
        Serial.println("!!!EMERGENCY STOP COMMAND RECEIVED!!!");  // print in serial monitor
      } 
      else if (rxValue.equalsIgnoreCase("CLEAR EMERGENCY") || rxValue.equalsIgnoreCase("CLEAR")) {  // 2. Priority Check: Resume operation if "CLEAR EMERGENCY" (or "CLEAR") is received
        clearEmergencyFlag = true;  // The Clear Emergency order got RECEIVED
        Serial.println(">>>CLEAR EMERGENCY COMMAND RECEIVED<<<");  // print in serial monitor
      }
      else {  // 3. normal operation
        receivedCommand = rxValue; // Store the incoming message directly for the FSM to process in STATE_PARSE_CMD
        newCommandReceived = true; // Raise flag so the FSM processes it
        Serial.print("Received from Mobile: ");
        Serial.println(rxValue);  // print the incoming message from mobile in serial monitor
      }
    }
  }
}

// Function 3: Send Feedback Message to Mobile App via Bluetooth Classic
void sendBTMessage(String message) {  // Function for Sending message but returns nothing in the code
  if (isBtStarted && deviceConnected) {  // we only send message when Bluetooth Classic is started and the ESP32-S is actually connected to the mobile
    String fullMsg = message + "\r\n"; // Append carriage return and newline (\r\n) so mobile terminal apps display each response on a separate clean line
    SerialBT.print(fullMsg);  // Send the formatted message directly to the mobile app over Bluetooth Classic
  }
}

// Function 4: Non-Blocking Status LED Indicator
void updateStatusLED() {  // Function to change BLUE BUILT-IN LED STATE but returns nothing in the code
  if (deviceConnected) {  // checks if ESP32-S And Mobile app is connected 
    digitalWrite(STATUS_LED_PIN, HIGH); // yes? then the blue led will be on as long as connected
  } else {  // if  ESP32-S And Mobile app is not connected 
    if (millis() - lastLedBlinkTime >= LED_BLINK_INTERVAL) {  // eqiuvalent to delay(500) but without stopping the ESP32-S or the code
      lastLedBlinkTime = millis();  // if 500 ms really passed , we count another new 500 ms for the next blink
      ledState = !ledState;  // reverse the state of the led, if high make it low , if low make it high
      digitalWrite(STATUS_LED_PIN, ledState);  // apply the change on the led. so it gives the blinking effect
    }
  }
}

// Function 5: Parse Incoming Command for Servo Motors
bool parseCommand(String cmd) {  // Function to take the a copy of the text from mobile app and returns true incase of right command else returns false
  cmd.trim();  // To clean empty Spaces or new line signs
  if (cmd.length() == 0 || cmd.endsWith(",")) {  // NEW: Reject empty messages or malformed/truncated messages ending with a trailing comma
    return false; // then return false
  }

  int tempTarget[NUM_SERVO];  // array of integers to temporary stores target angles for safety of servos incase of wrong angle command in one of the lastest servos in the message
  for (int i = 0; i < NUM_SERVO; i++) {  // Repeat the Order for each of the 6 Servos
    tempTarget[i] = targetAngle[i];  // if the whole message was correct we apply the changes in angle in the servos
  }

  int startIndex = 0;  // An indicator that starts at the first letter of the message from the mobile app that we will start cutting from
  while (startIndex < cmd.length()) {  // as long as the message didn't end continue the loop
    int commaIndex = cmd.indexOf(',', startIndex);  // To search for the spot of the first ',' starting from "startIndex" and returns the ',' spot
    String pair;  // Initializing a variable to remove certain pairs

    if (commaIndex == -1) {  // check if there are any ',' left 
      pair = cmd.substring(startIndex); // start cutting from "startIndex" to the end of the message and store it in "pair" 
      startIndex = cmd.length(); // moves the indicator to the first Index after the ','
    } else { // ',' detected 
      pair = cmd.substring(startIndex, commaIndex); // start cutting the text from "startIndex to before the ',' 
      startIndex = commaIndex + 1; // move the indicator to after the ','
    }

    pair.trim();  // remove any extra spaces after the ','
    int colonIndex = pair.indexOf(':'); // searching for the ':' in the pair
    if (colonIndex == -1) { // if not found 
      return false; // then wrong wording of the message
    }

    String servoStr = pair.substring(0, colonIndex); // Extract the substring before ":" representing the servo number as text
    String angleStr = pair.substring(colonIndex + 1); // Extract the substring after ":" representing the target angle as text
    servoStr.trim(); // Remove any extra spaces around the servo number text
    angleStr.trim(); // Remove any extra spaces around the angle value text

    if (servoStr.length() == 0 || angleStr.length() == 0) { // Reject the command if either the servo number or angle value is empty (e.g., ":90" or "0:")
      return false; // Return false because the pair is missing a value
    }

    for (unsigned int i = 0; i < servoStr.length(); i++) { // Loop through every character of servoStr to verify it contains only digits
      if (!isDigit(servoStr[i])) return false; // Reject immediately if a non-digit character is found (prevents "abc".toInt() from returning 0)
    }
    for (unsigned int i = 0; i < angleStr.length(); i++) { // new Loop through every character of angleStr to verify it contains only digits
      if (!isDigit(angleStr[i])) return false; // Reject immediately if a non-digit character is found
    }

    int servoIdx = servoStr.toInt(); // Convert the validated servo number text to an integer
    int angleVal = angleStr.toInt(); // Convert the validated angle value text to an integer

    if (servoIdx < 0 || servoIdx >= NUM_SERVO || angleVal < SERVO_MIN_ANGLE[servoIdx] || angleVal > SERVO_MAX_ANGLE[servoIdx]) {  // NEW: Enforce per-joint mechanical angle limits (instead of generic 0-180) so manual commands cannot stall or break servos
      return false;
    }

    tempTarget[servoIdx] = angleVal;  // store the values temporary
  }

  useCoordinatedMove = false; // AUTO-S3: Manual arm control uses standard sequential mode
  for (int i = 0; i < NUM_SERVO; i++) {  // Repeat the Order for each of the 6 Servos
    targetAngle[i] = tempTarget[i];  // if the whole message was correct we apply the changes in angle in the servos
  }
  return true;  // reaching here means right command so we return true
}

// Function 6: Strict Hierarchical Command & Mode Dispatcher
// Returns: 0 = Invalid Command or Wrong Mode | 1 = Mode Changed (No Servo Motion) | 2 = Valid Motion or Sorting Started
int processIncomingCommand(String cmd) {
  cmd.trim(); // Remove any extra spaces or newline characters
  cmd.toUpperCase(); // Convert command to uppercase so 'm', 'r', 'arm' work just like 'M', 'R', 'ARM'

  if (cmd.length() == 0) { // Reject empty commands
    return 0;
  }

  // Global Exit / Back Navigation & Status Commands (Work from any active sub-mode)
  if (cmd == "0" || cmd == "EXIT") { // Return all the way back to the Main Standby Menu
    currentMode = MODE_STANDBY;
    sendBTMessage("MODE:STANDBY");
    Serial.println("Switched Mode -> MODE_STANDBY");
    return 1;
  }
  if (cmd == "BACK") { // Go back one menu level
    if (currentMode == MODE_ARM_CONTROL || currentMode == MODE_MANUAL_SORT) {
      currentMode = MODE_MANUAL_MENU;
      sendBTMessage("MODE:MANUAL_MENU");
      Serial.println("Switched Mode -> MODE_MANUAL_MENU");
    } else {
      currentMode = MODE_STANDBY;
      sendBTMessage("MODE:STANDBY");
      Serial.println("Switched Mode -> MODE_STANDBY");
    }
    return 1;
  }
  if (cmd == "BINS" || cmd == "STATUS") { // BIN-MON: Allow Mobile App to request current bin counts anytime
    sendBinCountsBT();
    return 1;
  }

  switch (currentMode) {

    // Level 1: Main Standby Menu (Must receive 'M' for Manual or 'A' for Automatic)
    case MODE_STANDBY:
      if (cmd == "M" || cmd == "MANUAL") {
        currentMode = MODE_MANUAL_MENU; // Enter Manual Mode Menu
        sendBTMessage("MODE:MANUAL_MENU");
        Serial.println("Entered Manual Mode -> Waiting for Sub-Mode ('1' Arm Control or '2' Manual Sort)");
        return 1;
      }
      // AUTO: Enter Automatic AI Sorting Mode directly when 'A' or 'AUTO' is received
      else if (cmd == "A" || cmd == "AUTO") {
        currentMode = MODE_AUTO_SORT; // Switch to Automatic Sorting Mode
        sendBTMessage("MODE:AUTO_SORT"); // Confirm mode switch to Mobile App
        Serial.println("Entered Automatic Mode -> Waiting for 'LETTER,X,Y' (e.g., R,4.5,16.0)");
        return 1;
      }
      return 0; // Block everything else until 'M' or 'A' is received

    // Level 2: Inside Manual Mode Menu (Must choose '1' Arm Control or '2' Manual Sorting)
    case MODE_MANUAL_MENU:
      if (cmd == "1" || cmd == "ARM") {
        currentMode = MODE_ARM_CONTROL; // Enter Sub-Mode 1: Direct Robotic Arm Control
        sendBTMessage("MODE:ARM_CONTROL");
        Serial.println("Entered Sub-Mode 1 -> Robotic Arm Control");
        return 1;
      } 
      else if (cmd == "2" || cmd == "SORT") {
        currentMode = MODE_MANUAL_SORT; // Enter Sub-Mode 2: 3-Bin Manual Sorting
        sendBTMessage("MODE:MANUAL_SORT");
        Serial.println("Entered Sub-Mode 2 -> Manual Sorting");
        return 1;
      }
      return 0; // Block angles or sorting commands until '1' or '2' is chosen

    // Level 3A: Robotic Arm Control Sub-Mode (Accepts "0:90,1:45" or "H"/"HOME")
    case MODE_ARM_CONTROL:
      if (cmd == "H" || cmd == "HOME") {
        isSortingTask = false;
        isAutoSortingCycle = false; // GRIP-FB: Not a sorting task
        activeBinIndex = -1; // BIN-MON: Not a sorting task
        currentSortStep = SORT_NONE;
        startSafeReturnHome(); // NEW: Lift Shoulder & Elbow clear before rotating Base back to HOME_ANGLES
        return 2;
      }
      if (parseCommand(cmd)) { // Validate joint:angle pairs using our existing parser
        isSortingTask = false;
        isAutoSortingCycle = false; // GRIP-FB: Not a sorting task
        activeBinIndex = -1; // BIN-MON: Not a sorting task
        currentSortStep = SORT_NONE;
        homingLiftPending = false; // NEW: Clear safe homing lift flag for normal manual joint commands
        return 2;
      }
      return 0;

    // Level 3B: Manual Sorting Sub-Mode (Accepts 3-Bin Sorting Letters or "H"/"HOME")
    case MODE_MANUAL_SORT: {
      if (cmd == "H" || cmd == "HOME") {
        isSortingTask = false;
        isAutoSortingCycle = false; // GRIP-FB: Not a sorting task
        activeBinIndex = -1; // BIN-MON: Not a sorting task
        currentSortStep = SORT_NONE;
        startSafeReturnHome(); // NEW: Lift Shoulder & Elbow clear before rotating Base back to HOME_ANGLES
        return 2;
      }

      // BIN-MON: Validate single letter & load target bin posture (Bin 1: R,S,P | Bin 2: B,T,L | Bin 3: G,C,Z) AND set activeBinIndex
      if (cmd.length() != 1 || !selectBinByLetter(cmd[0])) {
        return 0; // Unrecognized command in Manual Sorting mode
      }

      // Check if the arm is already safely at HOME_ANGLES before starting the sorting cycle
      bool atHome = true; // Initially assume arm is already aligned at HOME_ANGLES with gripper open
      for (int i = 0; i < NUM_SERVO; i++) { // Check all 6 servos against HOME_ANGLES
        if (currentAngle[i] != HOME_ANGLES[i]) { // If any servo is not at HOME_ANGLES, mark atHome as false
          atHome = false;
          break;
        }
      }

      // Initialize the Sorting Sequence safely depending on the arm's starting posture
      isSortingTask = true;
      isAutoSortingCycle = false; // GRIP-FB: Mark this cycle as Manual Sorting (used if slip retry triggers)
      gripRetryCount = 0;         // GRIP-FB: Reset retry counter for this new object
      gripAbortReason = 0;        // GRIP-FB: Clear any previous abort reason
      gripContactLocked = false;  // GRIP-FB: Reset tactile contact lock
      gripContactStartTime = 0;   // GRIP-FB: Reset contact debounce timer
      gripDropStartTime = 0;      // GRIP-FB: Reset drop debounce timer
      homingLiftPending = false;  // NEW: Clear manual safe homing flag when starting a sorting cycle
      useCoordinatedMove = false; // AUTO-S3: Manual sorting uses standard sequential mode
      if (atHome) { // Arm is already at safe HOME hover with gripper open -> descend cleanly to PICK_ANGLES before grabbing
        currentSortStep = SORT_DESCEND_TO_PICK; // NEW: Descend from HOME hover down around the object before closing gripper
        setTargetAnglesFromArray(PICK_ANGLES); // NEW: Move smoothly down to PICK_ANGLES with gripper open
      } else if (currentAngle[5] != GRIPPER_OPEN_ANGLE) { // Arm was moved manually and gripper is closed -> open gripper in place first so it doesn't knock the object
        currentSortStep = SORT_PREPARE_OPEN;
        for (int i = 0; i < NUM_SERVO; i++) { // Keep joints 0..4 holding their current angles while opening gripper first
          targetAngle[i] = currentAngle[i];
        }
        targetAngle[5] = GRIPPER_OPEN_ANGLE; // Open gripper fingers in place before moving to HOME
      } else if (currentAngle[0] != HOME_ANGLES[0] && (currentAngle[1] != LIFT_SHOULDER_ANGLE || currentAngle[2] != LIFT_ELBOW_ANGLE)) { // NEW: Gripper is open, arm is away from HOME and not lifted -> lift clear before rotating Base
        currentSortStep = SORT_PREPARE_LIFT; // NEW: Lift Shoulder & Elbow clear before Base rotates to HOME_ANGLES
        for (int i = 0; i < NUM_SERVO; i++) { // NEW: Hold Base, Wrists, and Gripper at their current angles while lifting
          targetAngle[i] = currentAngle[i]; // NEW: Prevent Base from rotating while arm is lowered
        }
        targetAngle[1] = LIFT_SHOULDER_ANGLE; // NEW: Raise Shoulder to safe clearance height
        targetAngle[2] = LIFT_ELBOW_ANGLE;    // NEW: Adjust Elbow to safe clearance height
      } else { // Gripper is already open and Base/height are safe -> move directly to HOME_ANGLES first before descending to pick
        currentSortStep = SORT_PREPARE_HOME;
        setTargetAnglesFromArray(HOME_ANGLES); // Align arm safely at HOME_ANGLES above the pick platform
      }
      return 2;
    }

    // AUTO: Level 2B - Automatic AI Sorting Mode (Accepts "LETTER,X,Y" or "H"/"HOME")
    case MODE_AUTO_SORT: {
      if (cmd == "H" || cmd == "HOME") { // Allow returning HOME safely inside Auto Mode
        isSortingTask = false;
        isAutoSortingCycle = false; // GRIP-FB: Not a sorting task
        activeBinIndex = -1; // BIN-MON: Not a sorting task
        currentSortStep = SORT_NONE;
        startSafeReturnHome();
        return 2;
      }

      char itemLetter = '\0'; // Will hold the parsed sorting letter (e.g., 'R')
      float itemX = 0.0f;     // Will hold the parsed X coordinate in cm
      float itemY = 0.0f;     // Will hold the parsed Y coordinate in cm

      // Step 1: Parse and validate the incoming "LETTER,X,Y" message
      if (!parseAutoCommand(cmd, itemLetter, itemX, itemY)) {
        return 0; // Invalid format -> sends "ERROR, Try again"
      }

      // Step 2: Validate the letter and load its target bin (BIN1, BIN2, or BIN3) + activeBinIndex
      if (!selectBinByLetter(itemLetter)) {
        return 0; // Unrecognized sorting letter -> sends "ERROR, Try again"
      }

      // Step 3: Store coordinates & run Inverse Kinematics calculation
      autoTargetX = itemX;
      autoTargetY = itemY;

      // AUTO-S2: Calculate both Pre-Pick (4cm before object) and Pick (at object) servo angles
      if (!calculateAutoPickPostures(autoTargetX, autoTargetY)) {
        activeBinIndex = -1; // BIN-MON: Clear active bin index since this command was rejected
        sendBTMessage("ERROR:OUT_OF_REACH"); // Tell Mobile App this (X, Y) cannot be reached safely
        Serial.println("[AUTO REJECTED] Target is OUT OF REACH or exceeds servo limits!");
        return 1; // Return 1 so FSM stays in IDLE without sending a duplicate "ERROR, Try again"
      }

      // Print calculated postures on Serial Monitor for debugging and calibration
      Serial.print("[AUTO IK OK] Letter: ");
      Serial.print(itemLetter);
      Serial.print(" | App(X,Y): (");
      Serial.print(autoTargetX);
      Serial.print(", ");
      Serial.print(autoTargetY);
      Serial.println(") cm");
      printAngleArray("  -> Pre-Pick (4cm before, Gripper Closed): ", autoPrePickAngles);
      printAngleArray("  -> Final Pick (At object, Gripper Open) : ", autoPickAngles);

      // AUTO-S3 Step 4: Start the actual Automatic Sorting Sequence!
      isSortingTask = true;
      isAutoSortingCycle = true; // GRIP-FB: Mark this cycle as Automatic Sorting (used if slip retry triggers)
      gripRetryCount = 0;        // GRIP-FB: Reset retry counter for this new object
      gripAbortReason = 0;       // GRIP-FB: Clear any previous abort reason
      gripContactLocked = false; // GRIP-FB: Reset tactile contact lock
      gripContactStartTime = 0;  // GRIP-FB: Reset contact debounce timer
      gripDropStartTime = 0;     // GRIP-FB: Reset drop debounce timer
      homingLiftPending = false;
      useCoordinatedMove = false;

      if (currentAngle[5] != GRIPPER_CLOSE_ANGLE) { // Step A1: Close gripper in place first so fingers are compact while approaching
        currentSortStep = SORT_AUTO_CLOSE_GRIP;
        for (int i = 0; i < NUM_SERVO; i++) { // Hold joints 0..4 steady while closing gripper
          targetAngle[i] = currentAngle[i];
        }
        targetAngle[5] = GRIPPER_CLOSE_ANGLE; // Close gripper
        Serial.println("Auto Sort Started -> Step A1: Closing Gripper...");
      } else if (currentAngle[1] != LIFT_SHOULDER_ANGLE || currentAngle[2] != LIFT_ELBOW_ANGLE) { // Already closed -> Step A2: Lift arm clear first
        currentSortStep = SORT_AUTO_LIFT_SAFE;
        for (int i = 0; i < NUM_SERVO; i++) {
          targetAngle[i] = currentAngle[i];
        }
        targetAngle[1] = constrain(LIFT_SHOULDER_ANGLE, SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
        targetAngle[2] = constrain(LIFT_ELBOW_ANGLE, SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
        Serial.println("Auto Sort Started -> Step A2: Lifting Arm Clear...");
      } else { // Already closed and lifted -> Step A3: Rotate Base toward object (X, Y)
        currentSortStep = SORT_AUTO_ALIGN_BASE;
        for (int i = 0; i < NUM_SERVO; i++) {
          targetAngle[i] = currentAngle[i];
        }
        targetAngle[0] = autoPrePickAngles[0]; // Aim Base at object
        targetAngle[3] = autoPrePickAngles[3]; // Keep Wrist Roll flat
        targetAngle[4] = autoPrePickAngles[4]; // Pre-align Wrist Pitch
        Serial.println("Auto Sort Started -> Step A3: Rotating Base Toward Object...");
      }

      return 2; // Return 2 so FSM sends "SORTING..." and enters STATE_MOVING!
    }

    default:
      return 0;
  }
}

// AUTO Function 1: Verify that a piece of text is a valid decimal number (handles '-', '.', and digits)
bool isValidFloatString(String s) {
  s.trim(); // Remove any accidental spaces around the number
  if (s.length() == 0) return false; // Reject empty text

  bool hasDigit = false; // Must contain at least one real digit (0-9)
  bool hasDot = false;   // Allow at most ONE decimal point ('.')

  for (unsigned int i = 0; i < s.length(); i++) {
    char c = s[i]; // Read one character at a time
    if (i == 0 && (c == '-' || c == '+')) {
      continue; // A minus or plus sign is ONLY allowed as the very first character (e.g., "-4.5")
    } else if (c == '.') {
      if (hasDot) return false; // Reject if there is a second dot (like "4.5.2")
      hasDot = true;            // Mark that we saw the decimal point
    } else if (isDigit(c)) {
      hasDigit = true; // Valid digit found
    } else {
      return false; // Reject any weird letter or symbol (like "4a" or "12cm")
    }
  }
  return hasDigit; // Return true ONLY if we saw at least one digit (rejects "-" or "." alone)
}

// AUTO / BIN-MON Function 2: Shared helper to load BIN1, BIN2, or BIN3 angles AND record activeBinIndex (0, 1, or 2)
bool selectBinByLetter(char letter) {
  // Bin 1: Red ('R'), Square ('S'), Paper ('P')
  if (letter == 'R' || letter == 'S' || letter == 'P') {
    for (int i = 0; i < NUM_SERVO; i++) {
      activeBinAngles[i] = BIN1_ANGLES[i]; // Copy Bin 1 angles into activeBinAngles
    }
    activeBinIndex = 0; // BIN-MON: Record Bin 1 (index 0) for counter increment upon release
    Serial.println("Target Selected -> BIN 1 (Red / Square / Paper)");
    return true;
  }
  // Bin 2: Blue ('B'), Triangle ('T'), Plastic ('L')
  else if (letter == 'B' || letter == 'T' || letter == 'L') {
    for (int i = 0; i < NUM_SERVO; i++) {
      activeBinAngles[i] = BIN2_ANGLES[i]; // Copy Bin 2 angles into activeBinAngles
    }
    activeBinIndex = 1; // BIN-MON: Record Bin 2 (index 1) for counter increment upon release
    Serial.println("Target Selected -> BIN 2 (Blue / Triangle / Plastic)");
    return true;
  }
  // Bin 3: Green ('G'), Circle ('C'), Glass ('Z')
  else if (letter == 'G' || letter == 'C' || letter == 'Z') {
    for (int i = 0; i < NUM_SERVO; i++) {
      activeBinAngles[i] = BIN3_ANGLES[i]; // Copy Bin 3 angles into activeBinAngles
    }
    activeBinIndex = 2; // BIN-MON: Record Bin 3 (index 2) for counter increment upon release
    Serial.println("Target Selected -> BIN 3 (Green / Circle / Glass)");
    return true;
  }
  return false; // Unknown letter -> reject
}

// AUTO Function 3: Split & Validate Automatic Mode Message "LETTER,X,Y" (Example: "R,-3.5,16.0")
bool parseAutoCommand(String cmd, char &outLetter, float &outX, float &outY) {
  // Find the positions of the two commas separating LETTER, X, and Y
  int firstComma = cmd.indexOf(','); // Position of first comma
  if (firstComma == -1) return false; // Missing first comma -> invalid

  int secondComma = cmd.indexOf(',', firstComma + 1); // Position of second comma
  if (secondComma == -1) return false; // Missing second comma -> invalid

  // Make sure there is NO third comma (rejects extra junk like "R,4,15,99")
  if (cmd.indexOf(',', secondComma + 1) != -1) return false;

  // Cut the message into 3 clean text pieces
  String letterStr = cmd.substring(0, firstComma);              // Piece 1: Sorting Letter
  String xStr      = cmd.substring(firstComma + 1, secondComma); // Piece 2: X coordinate
  String yStr      = cmd.substring(secondComma + 1);            // Piece 3: Y coordinate

  letterStr.trim(); // Remove extra spaces
  xStr.trim();
  yStr.trim();

  // Check Piece 1: Must be exactly 1 character (like "R")
  if (letterStr.length() != 1) return false;

  // Check Pieces 2 & 3: Both X and Y must be valid decimal numbers
  if (!isValidFloatString(xStr) || !isValidFloatString(yStr)) return false;

  // Convert text to actual char and float values
  char parsedLetter = letterStr[0];
  float parsedX = xStr.toFloat();
  float parsedY = yStr.toFloat();

  // AUTO-S2: Safety check (robotY > 0) runs inside calculateAutoPickPostures() after adding ORIGIN_OFFSET_Y.

  // Save the validated results into the output variables (passed by reference with '&')
  outLetter = parsedLetter;
  outX = parsedX;
  outY = parsedY;
  return true; // Everything is valid!
}

// AUTO-S2 Function 1: Helper to print a 6-servo angle array clearly on Serial Monitor
void printAngleArray(const char* label, const int angles[]) {
  Serial.print(label);
  Serial.print("[Base:");  Serial.print(angles[0]);
  Serial.print(", Shld:"); Serial.print(angles[1]);
  Serial.print(", Elbw:"); Serial.print(angles[2]);
  Serial.print(", WRol:"); Serial.print(angles[3]);
  Serial.print(", WPit:"); Serial.print(angles[4]);
  Serial.print(", Grip:"); Serial.print(angles[5]);
  Serial.println("]");
}

// AUTO-S2 Function 2: Inverse Kinematics (IK) Solver for a single target distance (reachR) and height (targetZ)
// Returns true if the point is physically reachable and ALL 6 servo angles are inside safe limits
bool solveArmIKForPoint(float baseAngleDeg, float reachR, float targetZ, int gripperAngle, int outAngles[]) {
  // Step 1: Convert Gripper Pitch angle from degrees to radians (C++ sin/cos use radians)
  float pitchRad = AUTO_GRIPPER_PITCH_DEG * (PI / 180.0f);

  // Step 2: Calculate where the Wrist Pitch joint (Servo 5) must be so the gripper tip lands at (reachR, targetZ)
  float r = reachR - (ARM_L3 * cos(pitchRad));                 // Horizontal distance from Shoulder to Wrist
  float z = (targetZ - ARM_H_BASE) - (ARM_L3 * sin(pitchRad)); // Vertical distance from Shoulder to Wrist

  // Safety Check A: Wrist must stay at least 1.0 cm in front of the Shoulder axis (prevents hitting the base)
  if (r <= 1.0f) {
    Serial.print("IK Fail: Target too close to base (r = ");
    Serial.print(r);
    Serial.println(" cm)");
    return false;
  }

  // Step 3: Straight-line distance (D) from Shoulder axis to Wrist axis (Pythagorean theorem)
  float D = sqrt(r * r + z * z);

  // Safety Check B: Triangle Inequality -> Can links L1 and L2 physically reach distance D?
  float maxReach = (ARM_L1 + ARM_L2) - 0.1f; // Small 0.1 cm margin so arm never locks completely straight
  float minReach = fabs(ARM_L1 - ARM_L2) + 0.1f;
  if (D > maxReach || D < minReach) {
    Serial.print("IK Fail: Distance D=");
    Serial.print(D);
    Serial.print(" cm is outside [");
    Serial.print(minReach);
    Serial.print(", ");
    Serial.print(maxReach);
    Serial.println("] cm");
    return false;
  }

  // Step 4: Law of Cosines to find Shoulder elevation (theta1) and Elbow interior angle (gamma)
  // Using "Elbow-Up" solution so the elbow bends UPWARD away from the table
  float alpha = atan2(z, r); // Angle of the line from Shoulder to Wrist (radians)

  float cosBeta = (ARM_L1 * ARM_L1 + D * D - ARM_L2 * ARM_L2) / (2.0f * ARM_L1 * D);
  cosBeta = constrain(cosBeta, -1.0f, 1.0f); // Protect acos() from tiny floating-point rounding errors
  float beta = acos(cosBeta);

  float theta1Deg = (alpha + beta) * (180.0f / PI); // Link L1 angle above horizontal (90 = straight UP)

  float cosGamma = (ARM_L1 * ARM_L1 + ARM_L2 * ARM_L2 - D * D) / (2.0f * ARM_L1 * ARM_L2);
  cosGamma = constrain(cosGamma, -1.0f, 1.0f); // Protect acos() from NaN
  float gammaDeg = acos(cosGamma) * (180.0f / PI); // Interior angle between L1 and L2 (90 = L-shape, 180 = straight)

  // Step 5: Find Link L2 angle and calculate Wrist Pitch so Gripper holds AUTO_GRIPPER_PITCH_DEG
  float phi2Deg = theta1Deg + gammaDeg - 180.0f;            // Absolute angle of L2 relative to horizontal
  float theta3RelDeg = AUTO_GRIPPER_PITCH_DEG - phi2Deg;    // Relative pitch angle of Gripper with respect to L2

  // Step 6: Convert geometric angles into actual Servo angles (0-180) using calibration constants
  int tempAngles[NUM_SERVO];
  tempAngles[0] = (int)round(baseAngleDeg);                                                         // Base
  tempAngles[1] = (int)round(SHOULDER_VERTICAL_ANGLE + SHOULDER_DIR * (90.0f - theta1Deg));         // Shoulder
  tempAngles[2] = (int)round(ELBOW_90_ANGLE + ELBOW_DIR * (gammaDeg - 90.0f));                      // Elbow
  tempAngles[3] = WRIST_ROLL_FLAT_ANGLE;                                                            // Wrist Roll (flat)
  tempAngles[4] = (int)round(WRIST_PITCH_STRAIGHT_ANGLE + WRIST_PITCH_DIR * theta3RelDeg);          // Wrist Pitch
  tempAngles[5] = gripperAngle;                                                                     // Gripper

  // Safety Check C: Verify EVERY single servo angle fits inside SERVO_MIN_ANGLE[] .. SERVO_MAX_ANGLE[]
  for (int i = 0; i < NUM_SERVO; i++) {
    if (tempAngles[i] < SERVO_MIN_ANGLE[i] || tempAngles[i] > SERVO_MAX_ANGLE[i]) {
      Serial.print("IK Fail: Servo #");
      Serial.print(i);
      Serial.print(" angle (");
      Serial.print(tempAngles[i]);
      Serial.print(") outside safe range [");
      Serial.print(SERVO_MIN_ANGLE[i]);
      Serial.print("..");
      Serial.print(SERVO_MAX_ANGLE[i]);
      Serial.println("]");
      return false;
    }
  }

  // All checks passed! Copy valid angles to the output array
  for (int i = 0; i < NUM_SERVO; i++) {
    outAngles[i] = tempAngles[i];
  }
  return true;
}

// AUTO-S2 Function 3: Convert App (X, Y) -> Robot Base (X, Y) -> Solve both Pre-Pick and Final Pick postures
bool calculateAutoPickPostures(float appX, float appY) {
  // Step 1: Shift coordinates from your Table Origin (0,0) to the Robot Base Center
  float robotX = ORIGIN_OFFSET_X + appX;
  float robotY = ORIGIN_OFFSET_Y + appY;

  // Safety Check 1: Object must be strictly in front of the robot base (robotY > 1 cm)
  if (robotY <= 1.0f) {
    Serial.print("IK Fail: robotY (");
    Serial.print(robotY);
    Serial.println(" cm) is behind or on top of the Base!");
    return false;
  }

  // Step 2: Convert (robotX, robotY) to Polar Coordinates -> straight distance (R_obj) and Base angle
  float R_obj = sqrt(robotX * robotX + robotY * robotY); // Distance from Base center to object center
  float R_pre = R_obj - AUTO_APPROACH_OFFSET;            // Approach point 4.0 cm BEFORE the object

  float baseOffsetDeg = atan2(robotX, robotY) * (180.0f / PI);      // Angle right (+) or left (-) of center
  float baseAngleDeg  = BASE_CENTER_ANGLE + BASE_DIR * baseOffsetDeg; // Actual Base servo angle

  Serial.print("[IK Math] Robot(X,Y)=("); Serial.print(robotX); Serial.print(", "); Serial.print(robotY);
  Serial.print(") | R_obj="); Serial.print(R_obj);
  Serial.print(" cm | R_pre="); Serial.print(R_pre);
  Serial.print(" cm | BaseDeg="); Serial.println(baseAngleDeg);

  // Step 3: Solve IK for BOTH points before accepting the move (if either fails, reject the whole command!)
  // Point A: Pre-Pick (4 cm before object, Gripper CLOSED so fingers are compact while descending)
  if (!solveArmIKForPoint(baseAngleDeg, R_pre, AUTO_Z_PICK, GRIPPER_CLOSE_ANGLE, autoPrePickAngles)) {
    Serial.println("IK Fail: Could not solve Pre-Pick point!");
    return false;
  }

  // Point B: Final Pick (exact object center, Gripper OPEN so fingers slide around the object)
  if (!solveArmIKForPoint(baseAngleDeg, R_obj, AUTO_Z_PICK, GRIPPER_OPEN_ANGLE, autoPickAngles)) {
    Serial.println("IK Fail: Could not solve Final Pick point!");
    return false;
  }

  return true; // Both Pre-Pick and Final Pick postures are valid and safe!
}


// =========================================================================
// BIN-MON: Ultrasonic Sensors & ESP32 Flash Memory (Preferences / NVS)
// =========================================================================

// BIN-MON Function 1: Setup Ultrasonic Pins & Load Saved Bin Counters from ESP32 Flash Memory
void setupBinMemoryAndSensors() {
  for (int i = 0; i < NUM_BINS; i++) {
    pinMode(BIN_TRIG_PIN[i], OUTPUT);    // TRIG pin sends the ultrasonic sound pulse
    digitalWrite(BIN_TRIG_PIN[i], LOW);  // Start with TRIG LOW so no accidental pulse fires
    pinMode(BIN_ECHO_PIN[i], INPUT);     // ECHO pin listens for the returning echo (3.3V direct when Vcc = 3.3V)
  }

  // Open a permanent storage folder named "sfra_bins" inside ESP32 Flash (false = Read & Write mode)
  binPrefs.begin("sfra_bins", false);

  // Read saved counters from Flash (if this is the first time ever running, default value is 0)
  binCount[0] = binPrefs.getInt("b0", 0);
  binCount[1] = binPrefs.getInt("b1", 0);
  binCount[2] = binPrefs.getInt("b2", 0);

  Serial.print("BIN-MON Loaded from Flash -> Bin1: ");
  Serial.print(binCount[0]);
  Serial.print(" | Bin2: ");
  Serial.print(binCount[1]);
  Serial.print(" | Bin3: ");
  Serial.println(binCount[2]);
}

// BIN-MON Function 2: Save a Single Bin's Counter Permanently to ESP32 Flash Memory
void saveBinCount(int binIdx) {
  if (binIdx < 0 || binIdx >= NUM_BINS) return; // Safety check against invalid index

  const char* key = (binIdx == 0) ? "b0" : (binIdx == 1 ? "b1" : "b2"); // Choose key name ("b0", "b1", or "b2")
  binPrefs.putInt(key, binCount[binIdx]); // Write integer permanently to NVS Flash (survives power-off & reset)
}

// BIN-MON Function 3: Trigger ONE Ultrasonic Sensor and Return Distance in cm (-1.0 if Error/Disconnected)
float readUltrasonicCm(int binIdx) {
  if (binIdx < 0 || binIdx >= NUM_BINS) return -1.0f;

  // Send a clean 10-microsecond HIGH pulse on the TRIG pin to fire the sound wave
  digitalWrite(BIN_TRIG_PIN[binIdx], LOW);
  delayMicroseconds(2);
  digitalWrite(BIN_TRIG_PIN[binIdx], HIGH);
  delayMicroseconds(10);
  digitalWrite(BIN_TRIG_PIN[binIdx], LOW);

  // Measure how long (in microseconds) the ECHO pin stays HIGH waiting for the reflection
  unsigned long duration = pulseIn(BIN_ECHO_PIN[binIdx], HIGH, ULTRASONIC_TIMEOUT_US);

  if (duration == 0) {
    return -1.0f; // Timeout (no echo received or sensor unplugged) -> return -1 so we NEVER falsely wipe memory!
  }

  // Convert travel time to distance in cm: Speed of sound = 0.0343 cm/us, divided by 2 (round trip)
  float distanceCm = (duration * 0.0343f) / 2.0f;
  return distanceCm;
}

// BIN-MON Function 4: Send All 3 Bin Counters to Mobile App in Unified Format "BINS:c1,c2,c3"
void sendBinCountsBT() {
  String msg = "BINS:" + String(binCount[0]) + "," + String(binCount[1]) + "," + String(binCount[2]);
  sendBTMessage(msg);
  Serial.print("BIN-MON Sent to App -> ");
  Serial.println(msg);
}

// BIN-MON Function 5: Quick Startup/Connect Verification of All 3 Bins (Resets any bin confirmed empty)
void verifyAllBinsWithUltrasonic() {
  Serial.println("BIN-MON: Verifying all 3 bins with Ultrasonic sensors...");
  for (int b = 0; b < NUM_BINS; b++) {
    int emptyHits = 0;
    int validReads = 0;

    // Take 3 quick samples per bin (separated by 30ms so echoes die out cleanly)
    for (int s = 0; s < EMPTY_CONFIRM_STREAK; s++) {
      float d = readUltrasonicCm(b);
      if (d > 0.0f) {
        validReads++;
        // If measured distance is within (Baseline +/- Tolerance), nothing is blocking the beam -> Bin is EMPTY!
        if (fabs(d - BIN_EMPTY_DIST_CM[b]) <= BIN_DIST_TOLERANCE_CM) {
          emptyHits++;
        }
      }
      delay(30); // Short 30ms gap only once during fresh Bluetooth connect (servos are stationary)
    }

    // Only reset if ALL 3 reads succeeded and confirmed the bin is empty
    if (validReads == EMPTY_CONFIRM_STREAK && emptyHits == EMPTY_CONFIRM_STREAK) {
      if (binCount[b] != 0) {
        binCount[b] = 0;
        saveBinCount(b); // Update Flash memory to 0
        Serial.print("BIN-MON: Bin ");
        Serial.print(b + 1);
        Serial.println(" detected EMPTY on connect -> Reset counter & Flash to 0!");
      }
      emptyStreak[b] = 0;
    } else if (validReads == 0) {
      Serial.print("BIN-MON: Warning -> Ultrasonic #");
      Serial.print(b + 1);
      Serial.println(" not detected (keeping Flash memory count as-is).");
    }
  }
}

// BIN-MON Function 6: Non-Blocking Background Ultrasonic Monitor (Checks 1 bin every 300ms while IDLE)
void updateUltrasonicMonitoring() {
  if (millis() - lastUltrasonicTime < ULTRASONIC_CHECK_INTERVAL) {
    return; // Not time yet for the next sensor check
  }
  lastUltrasonicTime = millis();

  int b = nextBinToScan; // Current bin index (0, 1, or 2)
  float dist = readUltrasonicCm(b);

  if (dist > 0.0f) { // Only act on valid readings (ignore timeouts/unplugged sensors)
    // Check if sensor sees the fixed background component (within +/- BIN_DIST_TOLERANCE_CM)
    if (fabs(dist - BIN_EMPTY_DIST_CM[b]) <= BIN_DIST_TOLERANCE_CM) {
      // Bin appears EMPTY!
      if (binCount[b] > 0) { // Only need to reset if memory currently thinks there are items in this bin
        emptyStreak[b]++; // Count consecutive empty readings (debounce)
        if (emptyStreak[b] >= EMPTY_CONFIRM_STREAK) {
          binCount[b] = 0;       // Reset counter in RAM
          saveBinCount(b);       // Save 0 permanently to ESP32 Flash memory
          emptyStreak[b] = 0;    // Reset debounce counter
          Serial.print("BIN-MON: Bin ");
          Serial.print(b + 1);
          Serial.print(" EMPTIED (dist=");
          Serial.print(dist);
          Serial.println(" cm) -> Counter & Flash reset to 0!");
          if (deviceConnected) {
            sendBinCountsBT();   // Immediately inform Mobile App so it unlocks this bin!
          }
        }
      }
    } else {
      // Distance is significantly different from baseline (object is blocking the beam!) -> Trust memory counter
      emptyStreak[b] = 0; // Reset empty streak so random glitches never accumulate
    }
  }

  // Move to the next bin for the next 300ms cycle (0 -> 1 -> 2 -> 0)
  nextBinToScan = (nextBinToScan + 1) % NUM_BINS;
}


// =========================================================================
// GRIP-FB: Gripper Tactile Pushbutton Feedback & Slip Recovery Functions
// =========================================================================

// GRIP-FB Function 1: Setup Left & Right Gripper Pushbutton Pins with Internal Pull-Up Resistors
void setupGripperButtons() {
  pinMode(GRIP_BTN_LEFT_PIN, INPUT_PULLUP);  // Unpressed = HIGH (1), Pressed to GND = LOW (0)
  pinMode(GRIP_BTN_RIGHT_PIN, INPUT_PULLUP); // Unpressed = HIGH (1), Pressed to GND = LOW (0)
  Serial.print("GRIP-FB Initialized (Left=GPIO");
  Serial.print(GRIP_BTN_LEFT_PIN);
  Serial.print(", Right=GPIO");
  Serial.print(GRIP_BTN_RIGHT_PIN);
  Serial.print(") | Feedback Enabled = ");
  Serial.println(GRIP_ENABLE_FEEDBACK ? "TRUE" : "FALSE");
}

// GRIP-FB Function 2: Read Both Tactile Pushbuttons (Returns true ONLY when BOTH sides feel the object)
bool areBothGripButtonsPressed() {
  // With INPUT_PULLUP, pressing the button connects the pin to GND -> digitalRead() returns LOW
  bool leftPressed  = (digitalRead(GRIP_BTN_LEFT_PIN) == LOW);
  bool rightPressed = (digitalRead(GRIP_BTN_RIGHT_PIN) == LOW);
  return (leftPressed && rightPressed);
}

// GRIP-FB Function 3: Safely Abort Sorting if Object Was Missed (reason=1) or Dropped (reason=2)
void startGripAbortSequence(int reason) {
  gripAbortReason = reason;   // Store reason so STATE_FEEDBACK sends GRIP_MISSED or OBJECT_DROPPED
  activeBinIndex = -1;        // CRITICAL: Never increment bin counter for a missed or dropped object!
  waitingServoSwitch = false;
  waitingSortStepDelay = false;
  useCoordinatedMove = false;
  gripContactLocked = false;
  gripContactStartTime = 0;
  gripDropStartTime = 0;

  currentSortStep = SORT_ABORT_OPEN_GRIP; // Open gripper in place -> then lift clear -> then return HOME
  for (int i = 0; i < NUM_SERVO; i++) {   // Hold joints 0..4 steady while opening gripper
    targetAngle[i] = currentAngle[i];
  }
  targetAngle[5] = GRIPPER_OPEN_ANGLE;
}

// GRIP-FB Function 4: Automatically Re-Pick the Same Object with Tighter Grip After Slip During Lift
void startGripRetrySequence() {
  gripRetryCount++; // Each retry adds +GRIP_RETRY_SQUEEZE_STEP degrees of extra tightening!
  waitingServoSwitch = false;
  waitingSortStepDelay = false;
  useCoordinatedMove = false;
  gripContactLocked = false;
  gripContactStartTime = 0;
  gripDropStartTime = 0;

  int nextExtraDeg = GRIP_BASE_EXTRA_SQUEEZE + (gripRetryCount * GRIP_RETRY_SQUEEZE_STEP);
  Serial.print("GRIP-FB: Object slipped! Starting Retry #");
  Serial.print(gripRetryCount);
  Serial.print("/");
  Serial.print(MAX_GRIP_RETRIES);
  Serial.print(" with tighter squeeze (+");
  Serial.print(nextExtraDeg);
  Serial.println(" deg)...");
  sendBTMessage("RETRY_GRAB"); // Inform Mobile App that the arm is automatically re-grabbing the object

  if (isAutoSortingCycle) { // Automatic Mode -> Re-run the exact same saved (autoPrePickAngles / autoPickAngles) approach!
    currentSortStep = SORT_AUTO_CLOSE_GRIP;
    for (int i = 0; i < NUM_SERVO; i++) {
      targetAngle[i] = currentAngle[i];
    }
    targetAngle[5] = GRIPPER_CLOSE_ANGLE; // Close fingers compactly, lift clear, re-align, descend to Pre-Pick, open, advance, and grab tighter!
  } else { // Manual Sorting Mode -> Open gripper, return to HOME hover, descend to PICK_ANGLES, and grab tighter!
    currentSortStep = SORT_PREPARE_OPEN;
    for (int i = 0; i < NUM_SERVO; i++) {
      targetAngle[i] = currentAngle[i];
    }
    targetAngle[5] = GRIPPER_OPEN_ANGLE;
  }
}