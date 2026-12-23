// Libraries

#include <Wire.h>                     // I2C communication between ESP32 and PCA9685
#include <Adafruit_PWMServoDriver.h>  // Control servo motors through the 16-channel PCA9685 driver
#include <BluetoothSerial.h>          // Bluetooth Classic (SPP) serial communication with the Mobile App
#include <math.h>                     // AUTO: Math library for atan2() and round()

// System Constants

// Constants for PCA9685 to Control Servos
#define NUM_SERVO 6           // Number of used servo motors on PCA9685 channels 0 to 5
#define SERVO_MIN_TICK 120    // Calibrated PCA9685 pulse count for 0-degree angle
#define SERVO_MAX_TICK 510    // Calibrated PCA9685 pulse count for 180-degree angle
#define SERVO_FREQ 50         // Standard 50Hz servo PWM frequency (one pulse every 20ms)
#define PCA9685_ADDR 0x40     // Default I2C address of the PCA9685 servo driver board
#define PCA_CHANNEL_OFF 4096  // Special Full-OFF tick value that cuts PWM pulses on a PCA9685 channel

// Constants for Bluetooth Classic
#define BT_DEVICE_NAME "SFRA_ESP"  // Bluetooth Classic device name shown on the mobile phone (Sorting Factory Robotic Arm)

// Constants for Timing for Servos, Bluetooth and etc
#define SERVO_STEP_INTERVAL 30      // Time between each 1-degree servo step for smooth movement (30ms)
#define SERVO_WAKEUP_INTERVAL 500   // 500ms interval between energizing each servo one-by-one at startup
#define SERVO_REENABLE_DELAY_MS 15  // 15ms non-blocking stagger between channels when re-enabling OE to avoid current spikes
#define LED_BLINK_INTERVAL 500      // 500ms blink interval for the built-in blue LED while Bluetooth is disconnected
#define BT_RX_TIMEOUT 150           // 150ms wait after last received byte so Bluetooth jitter does not split commands
#define EMERGENCY_TIMEOUT_MS 30000  // Wait 30 seconds (30,000ms) in Emergency State before auto-returning HOME
#define SERVO_SWITCH_DELAY 200      // Wait 200ms after one servo finishes moving before starting the next servo
#define SORT_STEP_DELAY 300         // Wait 300ms between consecutive sorting steps for mechanical stability
#define SORT_RELEASE_DELAY 1500     // Wait 1500ms after opening gripper before returning to HOME
#define SERVO_SETTLE_DELAY_MS 500   // Wait 500ms after reaching HOME for the arm to settle before disabling OE
#define SERVO_IDLE_TIMEOUT_MS 1500  // Fallback 1500ms idle timeout before disabling OE when parked at HOME

// Calibrated Robotic Arm Gripper Angles
// Joint Order: [0]=Base, [1]=Shoulder, [2]=Elbow, [3]=Wrist_Roll, [4]=Wrist_Pitch, [5]=Gripper
#define GRIPPER_OPEN_ANGLE 130   // Calibrated angle where the gripper fingers are open
#define GRIPPER_CLOSE_ANGLE 10   // Calibrated angle where the gripper fingers close on the object
#define GRIPPER_MIN_ANGLE 10     // Smaller gripper bound (10)
#define GRIPPER_MAX_ANGLE 130    // Larger gripper bound (130)

// AUTO: 1D X-Line Calibration Constants (ONLY 4 values to calibrate for Auto Mode!)
#define ORIGIN_OFFSET_X 0.2f      // AUTO: Horizontal offset in cm from Robot Base center to Camera Origin (0.0 if centered)
#define ORIGIN_OFFSET_Y 24.2f     // AUTO: Forward distance in cm from Robot Base center to the X-axis placement line
#define BASE_CENTER_ANGLE 130.0f  // AUTO: Base servo angle when pointing straight forward (+Y) perpendicular to the X-line
#define BASE_DIR 1                // AUTO: Direction (+1 or -1). +1 if higher Base angle moves toward +X, -1 if opposite
#define BASE_ANGLE_SCALE 1.3f
#define BASE_EXTRA_DEG 0.0f

// AUTO: Fixed Approach & Pick Angles for Shoulder & Elbow (Calibrated for the X-line)
#define AUTO_LIFT_SHOULDER_ANGLE 25  // AUTO: Raised Shoulder clearance angle before rotating Base
#define AUTO_LIFT_ELBOW_ANGLE 0      // AUTO: Raised Elbow clearance angle before rotating Base
#define AUTO_PICK_SHOULDER_ANGLE 70  // AUTO: Lowered Shoulder pick angle on the X-line
#define AUTO_PICK_ELBOW_ANGLE 25     // AUTO: Lowered Elbow pick angle on the X-line

// Finite State Machine (FSM) States

// High-Level System Operating Modes (Controlled by Mobile App Menu)
enum SystemMode {
  MODE_STANDBY = 0,      // Initial state after Bluetooth connect, waiting for 'M' / 'MANUAL' or 'A' / 'AUTO'
  MODE_MANUAL_MENU = 1,  // Entered Manual Mode ('M'), waiting for Sub-Mode ('1' Arm Control or '2' Manual Sort)
  MODE_ARM_CONTROL = 2,  // Sub-Mode 1: Direct joint angle control (e.g., "0:90,2:45")
  MODE_MANUAL_SORT = 3,  // Sub-Mode 2: 3-Bin sorting via single-letter commands (R,S,P / B,T,L / G,C,Z)
  MODE_AUTO_SORT = 4     // AUTO: Automatic AI Sorting Mode (receives "LETTER,X" or "LETTER,X,Y" like "R,4.5")
};

// Robot Controller States
enum RobotState {
  STATE_INIT_SERVOS = 0,  // Sequential 1-by-1 wakeup of the 6 servos to HOME at startup, followed by OE idle disable
  STATE_WAIT_BT = 1,      // Waiting until Bluetooth Classic connection with the mobile app is established
  STATE_IDLE = 2,         // Connected and idle until a new command arrives from the mobile app
  STATE_PARSE_CMD = 3,    // Validates incoming message and decides action (Mode change, Manual Move, Sort, or Home)
  STATE_MOVING = 4,       // Smoothly steps servo motors toward target (manual move, homing, or multi-step sorting)
  STATE_FEEDBACK = 5,     // Sends DONE or SORT_DONE confirmation back to the mobile app when motion finishes
  STATE_EMERGENCY = 6     // Locked Emergency State: freezes arm for 30 seconds unless CLEAR / CLEAR EMERGENCY arrives
};

// Manual Sorting & Automatic Sorting Sequence Steps
enum SortStep {
  SORT_NONE = 0,                   // Not running a sorting cycle (normal manual joint move or HOME command)
  SORT_PREPARE_OPEN = 1,           // Manual Pre-Step (only if gripper is closed away from HOME): Open gripper in place first
  SORT_PREPARE_LIFT = 2,           // Manual Pre-Step (only if away from HOME and Base must rotate): Lift Shoulder & Elbow to HOME first
  SORT_PREPARE_HOME = 3,           // Manual Pre-Step (only if away from HOME): Move remaining joints to HOME_ANGLES with gripper open
  SORT_GRAB = 4,                   // Shared Step 1: Close gripper on the object
  SORT_BASE_BEFORE_BIN = 5,        // Shared Step 2: Rotate Base to 170 before starting the bin sorting sequence
  SORT_BIN_ELBOW = 6,              // Shared Step 3: Move Elbow to target bin angle before Shoulder and Base
  SORT_BIN_SHOULDER = 7,           // Shared Step 4: Move Shoulder to target bin angle before Base rotates
  SORT_TO_BIN = 8,                 // Shared Step 5: Rotate Base (and remaining joints) to the selected sorting bin
  SORT_RELEASE = 9,                // Shared Step 6: Open gripper to drop the object into the bin
  SORT_BASE_BEFORE_HOME = 10,      // Shared Step 7: Rotate Base to 170 before returning HOME to avoid hitting wires
  SORT_LIFT_AFTER_RELEASE = 11,    // Shared Step 8: Return Shoulder & Elbow to HOME angles clear of the bin walls before rotating Base
  SORT_RETURN_HOME = 12,           // Shared Step 9: Return Base and remaining servos to HOME_ANGLES
  SORT_AUTO_OPEN_GRIP = 13,        // AUTO Pre-Step (only if gripper is closed): Open gripper in place before approaching object
  SORT_AUTO_LIFT_SHOULDER = 14,    // AUTO Step A1: Move Shoulder to 25 (lift clear of table)
  SORT_AUTO_LIFT_ELBOW = 15,       // AUTO Step A2: Move Elbow to 0 (tuck clear before rotating Base)
  SORT_AUTO_BASE_TO_OBJ = 16,      // AUTO Step A3: Rotate Base to target angle calculated from X
  SORT_AUTO_LOWER_SHOULDER = 17,   // AUTO Step A4: Lower Shoulder to 70 above object
  SORT_AUTO_LOWER_ELBOW = 18,      // AUTO Step A5: Move Elbow to 25 around object -> then SORT_GRAB
  SORT_AUTO_RETURN_SHOULDER = 19,  // AUTO Step A6 (holding object): Lift Shoulder to 25 so object does not drag on table
  SORT_AUTO_RETURN_ELBOW = 20,     // AUTO Step A7 (holding object): Move Elbow to 0 before rotating Base
  SORT_AUTO_RETURN_BASE = 21       // AUTO Step A8 (holding object): Rotate Base back to HOME (130) -> then SORT_BASE_BEFORE_BIN
};

// PINOUT Definitions
#define STATUS_LED_PIN 2  // Built-in blue LED on GPIO2 used as Bluetooth connection indicator
#define PCA_OE_PIN 18     // GPIO18 wired to PCA9685 OE pin (Active-LOW: HIGH = outputs disabled, LOW = outputs enabled)
#define I2C_SDA_PIN 21    // GPIO21 I2C SDA pin connected to PCA9685
#define I2C_SCL_PIN 22    // GPIO22 I2C SCL pin connected to PCA9685

// Hardware & Bluetooth Objects
Adafruit_PWMServoDriver pwm = Adafruit_PWMServoDriver(PCA9685_ADDR);  // Create PCA9685 driver object at I2C address 0x40
BluetoothSerial SerialBT;                                             // Create BluetoothSerial object to manage Bluetooth Classic SPP

// Global Variables

// Angles
int currentAngle[NUM_SERVO] = {130, 60, 10, 60, 90, GRIPPER_OPEN_ANGLE};  // Tracks live joint angles (starts at HOME posture)
int targetAngle[NUM_SERVO]  = {130, 60, 10, 60, 90, GRIPPER_OPEN_ANGLE};  // Desired target angles for smooth stepping
int activeBinAngles[NUM_SERVO];   // Stores target angles of the currently selected bin (Bin 1, 2, or 3)
int savedTargetAngle[NUM_SERVO];  // Backup of interrupted target angles so CLEAR EMERGENCY can resume motion

// Per-Joint Mechanical Angle Safety Limits (Joints 0-4: 0..180, Joint 5 Gripper: 10..130)
const int SERVO_MIN_ANGLE[NUM_SERVO] = {0, 0, 0, 0, 0, GRIPPER_MIN_ANGLE};            // Minimum allowed angle per joint
const int SERVO_MAX_ANGLE[NUM_SERVO] = {180, 180, 180, 180, 180, GRIPPER_MAX_ANGLE};  // Maximum allowed angle per joint

// Safe Startup & Re-Enable Order (Energizes Gripper, Shoulder, Elbow, and Wrists before rotating Base)
const int WAKEUP_ORDER[NUM_SERVO] = {5, 1, 2, 3, 4, 0};

// Calibrated HOME Posture (Front object placement zone with gripper open to receive objects directly)
const int HOME_ANGLES[NUM_SERVO] = {130, 60, 10, 60, 90, GRIPPER_OPEN_ANGLE};

// Calibrated Target Angles for the 3 Inline Rear Sorting Bins
const int BIN1_ANGLES[NUM_SERVO] = {170, 0, 180, 60, 90, GRIPPER_CLOSE_ANGLE};  // Bin 1: Red (R) | Square (S) | Paper (P)
const int BIN2_ANGLES[NUM_SERVO] = {115, 0, 180, 60, 90, GRIPPER_CLOSE_ANGLE};  // Bin 2: Blue (B) | Triangle (T) | Plastic (L)
const int BIN3_ANGLES[NUM_SERVO] = {30, 0, 180, 60, 90, GRIPPER_CLOSE_ANGLE};   // Bin 3: Green (G) | Circle (C) | Metal (Z)

// AUTO: Latest target X coordinate & calculated Base servo angle
float autoTargetX = 0.0f;       // AUTO: Target object X position in cm (relative to Camera Origin)
int autoTargetBaseAngle = 130;  // AUTO: Calculated Base angle (0..180) to reach the object along the X-line

// States
SystemMode currentMode = MODE_STANDBY;         // Tracks which screen/mode the mobile app is currently operating in
RobotState currentState = STATE_INIT_SERVOS;   // Starts in STATE_INIT_SERVOS to wake servos one-by-one before Bluetooth starts
RobotState stateBeforeEmergency = STATE_IDLE;  // Stores robot state right before Emergency Stop so CLEAR returns properly
SortStep currentSortStep = SORT_NONE;          // Tracks which step of the sorting sequence is currently running
bool deviceConnected = false;                  // Current Bluetooth Classic connection state with Mobile App
bool prevDeviceConnected = false;              // Previous Bluetooth connection state to detect connect/disconnect transitions
bool isBtStarted = false;                      // True once Bluetooth Classic has started after startup wakeup finishes
bool ledState = LOW;                           // Current HIGH/LOW state of the blinking status LED while disconnected
int wakeupServoIndex = 0;                      // Counter (0 to 5) tracking which servo wakes up next in STATE_INIT_SERVOS
bool servosEnabled = false;                    // Tracks whether PCA9685 OE is enabled (LOW = true) or disabled (HIGH = false)
bool reenablingServos = false;                 // True while energizing channels one-by-one every 15ms after OE goes LOW
int reenableServoIndex = 0;                    // Counter (0 to 5) tracking which channel energizes next during OE re-enable

// Flags
bool newCommandReceived = false;             // Raised when a normal command arrives from the mobile app
bool emergencyStopFlag = false;              // Priority flag raised immediately when mobile sends 'E' or 'STOP'
bool clearEmergencyFlag = false;             // Priority flag raised when mobile sends 'CLEAR' or 'CLEAR EMERGENCY' within 30s
String receivedCommand = "";                 // Stores the latest complete command string from the mobile app
String btRxBuffer = "";                      // Buffer collecting incoming Bluetooth characters until newline or timeout
bool btRxOverflow = false;                   // Raised if incoming Bluetooth text exceeds 63 bytes so truncated commands are rejected
bool isSortingTask = false;                  // True when running a multi-step sorting cycle, false for single manual moves
bool isAutoSortingTask = false;              // AUTO: True when the active sorting cycle was started from MODE_AUTO_SORT
bool pausedSortOnDisconnect = false;         // True if Bluetooth disconnects mid-sorting so reconnect resumes from last angles
bool returningFromEmergency = false;         // Allows post-timeout auto-homing to finish even if Bluetooth is disconnected
bool btDisconnectedDuringEmergency = false;  // Remembers if Bluetooth dropped during emergency so mode resets to STANDBY after
bool homingLiftPending = false;              // True during Phase 1 of safe homing (lifting Shoulder & Elbow before rotating Base)
bool waitingServoSwitch = false;             // True during the 200ms pause between finishing one servo and starting the next
bool waitingSortStepDelay = false;           // True during the 300ms pause between consecutive steps of a sorting cycle
bool pendingSettleDisable = false;           // True after arriving at HOME while waiting 500ms before disabling OE

// Timers
unsigned long lastServoMoveTime = 0;       // Time in ms when a servo last stepped 1 degree
unsigned long lastServoWakeupTime = 0;     // Time in ms of the last startup servo wakeup step
unsigned long lastServoReenableTime = 0;   // Time in ms of the last 15ms staggered channel re-enable step
unsigned long lastLedBlinkTime = 0;        // Time in ms when the status LED last toggled
unsigned long lastBtCharTime = 0;          // Time in ms when the last Bluetooth character arrived
unsigned long emergencyStartTime = 0;      // Time in ms when Emergency Stop was triggered
unsigned long lastServoSwitchTime = 0;     // Time in ms when a servo finished moving (starts SERVO_SWITCH_DELAY)
unsigned long sortStepDelayStartTime = 0;  // Time in ms when a sorting step finished (starts SORT_STEP_DELAY)
unsigned long lastServoActivityTime = 0;   // Time in ms of last servo activity (used for settling and idle OE disable)

// Function Prototypes
int angleToPulse(int angle);
void writeServoPWM(int ch, int angle);
void setupPCA9685();
void startEnableServos();
void updateServoReenable();
void disableServos();
bool isArmAtSafeRest();
void manageServoIdleOE();
bool wakeupServosNonBlocking();
void copyAngles(int dest[], const int src[]);
void setTargetAnglesFromArray(const int angles[]);
bool needsLiftBeforeHome();
void startSafeReturnHome();
void enterMovingState();
bool updateServoSmooth();
bool updateSortingSequence();
void setupBT();
void readBTData();
void sendBTMessage(String message);
void updateStatusLED();
bool parseCommand(String cmd);
int processIncomingCommand(String cmd);
bool isValidFloatString(String s);                                 // AUTO: Checks if text is a real number like "-4.5" or "16"
bool selectBinByLetter(char letter);                               // AUTO: Loads BIN1, BIN2, or BIN3 angles based on the item letter
bool parseAutoCommand(String cmd, char &outLetter, float &outX);   // AUTO: Splits and validates "LETTER,X" (also accepts "LETTER,X,Y")
bool calculateAutoBaseAngle(float appX, int &outBaseAngle);        // AUTO: Converts X (cm) to validated Base angle (0..180)


void setup() {
  // Set pinMode before digitalWrite so Arduino-ESP32 Core v3.x configures GPIO18 cleanly
  pinMode(PCA_OE_PIN, OUTPUT);
  digitalWrite(PCA_OE_PIN, HIGH);     // Active-LOW: HIGH disables all 16 PCA9685 PWM outputs immediately at boot
  servosEnabled = false;              // Track disabled output state cleanly at startup

  Serial.begin(115200);               // Start USB Serial Monitor at 115200 baud
  pinMode(STATUS_LED_PIN, OUTPUT);    // Configure built-in blue LED pin as OUTPUT
  digitalWrite(STATUS_LED_PIN, LOW);  // Keep LED off at boot until Bluetooth connection state updates

  setupPCA9685();  // Initialize I2C and PCA9685 at 50Hz with all 16 channels cleared to Full-OFF (4096)

  Serial.println("ESP32-S Ready -> Starting 1-by-1 sequential servo wakeup to HOME...");
}


void loop() {
  updateStatusLED();  // Update GPIO2 LED (solid ON if connected, 500ms blink if disconnected)

  // Check Bluetooth connection state and read incoming characters without blocking loop()
  if (isBtStarted) {
    deviceConnected = SerialBT.hasClient();

    // Detect exact reconnect and disconnect transitions during Emergency or Auto-Homing to keep the app in sync
    if (!prevDeviceConnected && deviceConnected) {
      if (currentState == STATE_EMERGENCY) {
        sendBTMessage("LOCKED:SEND CLEAR");
        Serial.println("BT Reconnected during STATE_EMERGENCY -> Sent LOCKED:SEND CLEAR");
      } else if (returningFromEmergency) {
        sendBTMessage("EMERGENCY_TIMEOUT");
        Serial.println("BT Reconnected during Emergency Auto-Home -> Sent EMERGENCY_TIMEOUT");
      }
    }
    if (prevDeviceConnected && !deviceConnected) {
      if (currentState == STATE_EMERGENCY || returningFromEmergency) {
        btDisconnectedDuringEmergency = true;  // Remember disconnect so menu resets to STANDBY after recovery
      }
    }
    prevDeviceConnected = deviceConnected;

    readBTData();  // Non-blocking read of incoming Bluetooth commands
  }

  // Ignore any emergency flag while servos are still waking up at startup
  if (currentState == STATE_INIT_SERVOS && emergencyStopFlag) {
    emergencyStopFlag = false;
  }

  // 1. Highest Priority Guard: Enter STATE_EMERGENCY immediately on 'E' or 'STOP'
  if (emergencyStopFlag) {
    emergencyStopFlag = false;
    clearEmergencyFlag = false;
    newCommandReceived = false;
    waitingServoSwitch = false;
    waitingSortStepDelay = false;
    pendingSettleDisable = false;  // Cancel settle timer because outputs are being cut immediately

    // Save interrupted target angles and start the 30-second timer on initial emergency trigger
    if (currentState != STATE_EMERGENCY) {
      stateBeforeEmergency = currentState;
      copyAngles(savedTargetAngle, targetAngle);  // Backup targets in case CLEAR EMERGENCY resumes motion
      copyAngles(targetAngle, currentAngle);      // Freeze live targets at current positions
      emergencyStartTime = millis();
      currentState = STATE_EMERGENCY;
      sendBTMessage("EMERGENCY_STOPPED");
      Serial.println("!!! STATE_EMERGENCY ACTIVE -> 30-Second Timer Started !!!");
    }
    disableServos();  // Cut all PWM outputs immediately (OE = HIGH & channels Full-OFF)
  }

  // Ignore stray CLEAR commands if the robot is not currently in STATE_EMERGENCY
  if (currentState != STATE_EMERGENCY && clearEmergencyFlag) {
    clearEmergencyFlag = false;
  }

  // 2. Safety Guard: Handle Bluetooth Disconnect (Pause active sorting, or freeze manual control safely)
  if (currentState != STATE_INIT_SERVOS && currentState != STATE_EMERGENCY && !returningFromEmergency && !deviceConnected && currentState != STATE_WAIT_BT) {
    newCommandReceived = false;
    btRxBuffer = "";
    btRxOverflow = false;
    waitingServoSwitch = false;
    waitingSortStepDelay = false;

    if (isSortingTask) {
      pausedSortOnDisconnect = true;
      pendingSettleDisable = false;  // Keep OE LOW while paused mid-sort so gravity does not drop the arm or object
      currentState = STATE_WAIT_BT;
      Serial.println("BT Disconnected during Sorting! Paused at last angles -> Waiting to Reconnect...");
    } else {
      copyAngles(targetAngle, currentAngle);  // Stop manual movement at current angles
      currentSortStep = SORT_NONE;
      isSortingTask = false;
      isAutoSortingTask = false;  // AUTO: Clear auto sorting flag when disconnected outside a sorting task
      homingLiftPending = false;
      pausedSortOnDisconnect = false;
      currentMode = MODE_STANDBY;
      currentState = STATE_WAIT_BT;

      if (servosEnabled && isArmAtSafeRest()) {
        lastServoActivityTime = millis();
        pendingSettleDisable = true;   // Arm is parked at HOME -> disable OE once settled
      } else if (servosEnabled) {
        pendingSettleDisable = false;  // Gravity safety: keep holding torque active when away from HOME
        Serial.println("Notice: Arm is away from HOME on BT disconnect -> Keeping OE=LOW to prevent gravity drop");
      }
      Serial.println("BT Disconnected!!! , Returning to WAIT_BT_STATE");
    }
  }

  // Advance non-blocking 15ms per-channel servo re-enable stagger whenever active
  updateServoReenable();

  // 3. Main Finite State Machine (FSM)
  switch (currentState) {

    // State 0: Wake all 6 servos 1-by-1 (500ms apart) to HOME, schedule OE disable, and start Bluetooth
    case STATE_INIT_SERVOS: {
      bool allAwake = wakeupServosNonBlocking();
      if (allAwake) {
        lastServoActivityTime = millis();  // Start 500ms settling window now that all 6 servos are at HOME
        pendingSettleDisable = true;       // manageServoIdleOE() will pull OE HIGH after settling to stop trembling
        setupBT();                         // Start Bluetooth Classic ("SFRA_ESP") once all servos are awake
        currentState = STATE_WAIT_BT;
        Serial.println("All 6 Servos Woken to HOME -> Settling before OE=HIGH, Bluetooth Classic Started...");
      }
      break;
    }

    // State 1: Waiting for Mobile App Bluetooth Connection
    case STATE_WAIT_BT:
      if (deviceConnected) {
        newCommandReceived = false;
        btRxBuffer = "";
        btRxOverflow = false;
        if (pausedSortOnDisconnect) {
          pausedSortOnDisconnect = false;
          enterMovingState();  // Ensure OE is enabled and timers reset before resuming interrupted sort
          sendBTMessage(currentMode == MODE_AUTO_SORT ? "MODE:AUTO_SORT" : "MODE:MANUAL_SORT");  // AUTO: Sync mobile app screen/state back to whichever sorting mode was paused
          sendBTMessage("SORT_RESUMED");
          Serial.println("BT Reconnected -> Resuming Sorting from Last Angles");
        } else {
          currentMode = MODE_STANDBY;
          sendBTMessage("MODE:STANDBY");
          currentState = STATE_IDLE;
          Serial.println("BT Connected , Entering IDLE State");
        }
      }
      break;

    // State 2: Connected & Waiting for New Command from Mobile App
    case STATE_IDLE:
      if (newCommandReceived) {
        newCommandReceived = false;
        currentState = STATE_PARSE_CMD;
      }
      break;

    // State 3: Validate & Dispatch Incoming Command
    case STATE_PARSE_CMD: {
      int cmdResult = processIncomingCommand(receivedCommand);
      if (cmdResult == 2) {
        Serial.println("Valid Command -> Time to Move Servo Motors");
        enterMovingState();  // Start staggered OE enable, reset step timer, and switch to STATE_MOVING
        sendBTMessage(isSortingTask ? "SORTING..." : "Moving...");
      } else if (cmdResult == 1) {
        currentState = STATE_IDLE;  // Mode switch command (or already-handled error like OUT_OF_REACH) completed with no servo movement needed
      } else {
        Serial.print("Invalid Command Received: ");
        Serial.println(receivedCommand);
        sendBTMessage("ERROR, Try again");
        currentState = STATE_IDLE;
      }
      break;
    }

    // State 4: Step Servo Motors Smoothly Until Target Angles Are Reached
    case STATE_MOVING: {
      if (newCommandReceived) {
        newCommandReceived = false;
        sendBTMessage("BUSY");  // Reject extra normal commands while a movement is still in progress
        Serial.println("Command Rejected -> Robot is BUSY");
      }

      lastServoActivityTime = millis();  // Keep activity timer fresh during motion and inter-step delays

      bool missionComplete = false;
      if (isSortingTask) {
        missionComplete = updateSortingSequence();
      } else {
        missionComplete = updateServoSmooth();
        // If Phase 1 of safe homing finished lifting Shoulder & Elbow, start Phase 2 to rotate Base to HOME
        if (missionComplete && homingLiftPending) {
          homingLiftPending = false;
          setTargetAnglesFromArray(HOME_ANGLES);
          if (SERVO_SWITCH_DELAY > 0) {
            waitingServoSwitch = true;
            lastServoSwitchTime = millis();
          }
          missionComplete = false;
          Serial.println("Safe Home Lift Done -> Returning to HOME_ANGLES...");
        }
      }

      if (missionComplete) {
        currentState = STATE_FEEDBACK;
      }
      break;
    }

    // State 5: Send Completion Confirmation to Mobile App & Manage Post-Motion OE
    case STATE_FEEDBACK:
      if (isSortingTask) {
        sendBTMessage("SORT_DONE");
        Serial.println("Sorting Complete -> Sent SORT_DONE");
        isSortingTask = false;
      } else {
        sendBTMessage("DONE");
        Serial.println("Movement Complete -> Sent DONE");
      }
      isAutoSortingTask = false;  // AUTO: Clear auto sorting flag once cycle completes
      returningFromEmergency = false;
      homingLiftPending = false;

      lastServoActivityTime = millis();  // Mark motion completion time for non-blocking settling window
      if (servosEnabled && isArmAtSafeRest()) {
        pendingSettleDisable = true;     // Parked at HOME -> cut PWM after 500ms settle to prevent servo jitter
      } else if (servosEnabled) {
        pendingSettleDisable = false;    // Parked away from HOME -> keep OE LOW so arm holds its position against gravity
        Serial.println("Arm parked away from HOME -> Keeping OE=LOW for holding torque (send HOME to rest)");
      }

      if (btDisconnectedDuringEmergency) {
        btDisconnectedDuringEmergency = false;
        currentMode = MODE_STANDBY;
        sendBTMessage("MODE:STANDBY");
      }
      currentState = deviceConnected ? STATE_IDLE : STATE_WAIT_BT;
      break;

    // State 6: Locked Emergency State (Waits 30 Seconds for CLEAR / CLEAR EMERGENCY or Auto-Returns HOME)
    case STATE_EMERGENCY:
      if (clearEmergencyFlag) {
        clearEmergencyFlag = false;
        newCommandReceived = false;
        copyAngles(targetAngle, savedTargetAngle);  // Restore targets that were interrupted by Emergency Stop
        sendBTMessage("EMERGENCY_CLEARED");

        if (stateBeforeEmergency == STATE_MOVING) {
          enterMovingState();  // Re-enable servos safely and resume interrupted motion
          Serial.println("Emergency Cleared -> Resuming Movement");
        } else if (stateBeforeEmergency == STATE_FEEDBACK) {
          Serial.println("Emergency Cleared -> Completing Pending Feedback");
          currentState = STATE_FEEDBACK;
        } else {
          copyAngles(targetAngle, currentAngle);
          isSortingTask = false;
          isAutoSortingTask = false;  // AUTO: Clear auto sorting flag when unlocking from stationary state
          returningFromEmergency = false;
          homingLiftPending = false;
          if (btDisconnectedDuringEmergency) {
            btDisconnectedDuringEmergency = false;
            currentMode = MODE_STANDBY;
            sendBTMessage("MODE:STANDBY");
          }
          Serial.println("Emergency Cleared -> Returning to IDLE (OE stays HIGH until next move)");
          currentState = deviceConnected ? STATE_IDLE : STATE_WAIT_BT;
        }
      } else if (millis() - emergencyStartTime >= EMERGENCY_TIMEOUT_MS) {
        // 30 seconds expired without CLEAR -> cancel interrupted task and unlock or auto-return HOME
        currentSortStep = SORT_NONE;
        isSortingTask = false;
        isAutoSortingTask = false;  // AUTO: Clear auto sorting flag on emergency timeout
        pausedSortOnDisconnect = false;
        waitingServoSwitch = false;
        waitingSortStepDelay = false;
        homingLiftPending = false;
        newCommandReceived = false;

        if (stateBeforeEmergency == STATE_MOVING) {
          returningFromEmergency = true;
          startSafeReturnHome();  // Lift Shoulder & Elbow clear first before rotating Base back to HOME
          enterMovingState();
          sendBTMessage("EMERGENCY_TIMEOUT");
          Serial.println("30-Second Timeout -> Returning HOME Safely (Lift First)");
        } else {
          copyAngles(targetAngle, currentAngle);
          returningFromEmergency = false;
          sendBTMessage("EMERGENCY_TIMEOUT");
          if (btDisconnectedDuringEmergency) {
            btDisconnectedDuringEmergency = false;
            currentMode = MODE_STANDBY;
            sendBTMessage("MODE:STANDBY");
          }
          Serial.println("30-Second Timeout (Was Stationary) -> Unlocking without Motion (OE stays HIGH)");
          currentState = deviceConnected ? STATE_IDLE : STATE_WAIT_BT;
        }
      } else if (newCommandReceived) {
        // Block all regular commands while locked in Emergency State
        newCommandReceived = false;
        sendBTMessage("LOCKED:SEND CLEAR");
        Serial.println("Command Blocked -> Robot is in STATE_EMERGENCY");
      }
      break;

    // Fallback Safety Case
    default:
      currentState = STATE_WAIT_BT;
      break;
  }

  manageServoIdleOE();  // Non-blocking check to disable OE after settling/idle timeout ONLY when parked at HOME
}


// Servo Motor & PCA9685 Control Functions

// Convert Angle (0-180) to PCA9685 Pulse Ticks
int angleToPulse(int angle) {
  int safeAngle = constrain(angle, 0, 180);                        // Clamp input to valid 0..180 servo range
  return map(safeAngle, 0, 180, SERVO_MIN_TICK, SERVO_MAX_TICK);   // Map degrees linearly to calibrated tick counts
}

// Clamp Joint Angle to Mechanical Limits and Write Pulse to PCA9685 Channel
void writeServoPWM(int ch, int angle) {
  int safeJointAngle = constrain(angle, SERVO_MIN_ANGLE[ch], SERVO_MAX_ANGLE[ch]);  // Enforce per-joint safety bounds
  pwm.setPWM(ch, 0, angleToPulse(safeJointAngle));                                  // Send PWM tick count over I2C
}

// Initialize PCA9685 Driver Hardware with All Channels Cleared to Full-OFF
void setupPCA9685() {
  Wire.begin(I2C_SDA_PIN, I2C_SCL_PIN);  // Start I2C bus on SDA = GPIO21, SCL = GPIO22
  pwm.begin();                           // Wake PCA9685 oscillator
  pwm.setPWMFreq(SERVO_FREQ);            // Configure 50Hz update rate for standard hobby servos
  // Clear all 16 channels to Full-OFF (4096) while OE is HIGH so no servos jump when OE later goes LOW
  for (int i = 0; i < 16; i++) {
    pwm.setPWM(i, 0, PCA_CHANNEL_OFF);
  }
  Serial.println("PCA9685 Connected (0x40), 50Hz Set & All Channels Cleared (Full-OFF, OE=HIGH).");
}

// Start Non-Blocking Staggered Re-Enable of PCA9685 Outputs (OE = LOW)
void startEnableServos() {
  if (servosEnabled) {
    lastServoActivityTime = millis();  // Already enabled (or already staggering) -> just refresh activity timer
    return;
  }

  // Clear all 6 used channels to Full-OFF before pulling OE LOW so 0 servos draw inrush current simultaneously
  for (int i = 0; i < NUM_SERVO; i++) {
    pwm.setPWM(i, 0, PCA_CHANNEL_OFF);
  }

  digitalWrite(PCA_OE_PIN, LOW);  // Active-LOW: Enable PCA9685 output drivers while channels are still Full-OFF
  servosEnabled = true;

  // Energize the first servo in WAKEUP_ORDER immediately, then stagger the remaining 5 every 15ms using millis()
  int firstCh = WAKEUP_ORDER[0];
  writeServoPWM(firstCh, currentAngle[firstCh]);

  reenableServoIndex = 1;            // Next channel index in WAKEUP_ORDER to energize after 15ms
  reenablingServos = true;           // Hold servo stepping until all 6 channels finish energizing
  lastServoReenableTime = millis();  // Record timestamp for the 15ms non-blocking stagger
  lastServoActivityTime = millis();  // Refresh activity timestamp so idle manager does not disable OE
}

// Progress the 15ms Per-Channel Servo Re-Enable Stagger Without Blocking loop()
void updateServoReenable() {
  if (!reenablingServos) {
    return;  // Nothing to do when all servos are already energized or disabled
  }

  lastServoActivityTime = millis();  // Keep activity timer refreshed throughout the 75ms stagger window

  if (millis() - lastServoReenableTime < SERVO_REENABLE_DELAY_MS) {
    return;  // Wait until 15ms has elapsed since the previous channel was energized
  }
  lastServoReenableTime = millis();

  if (reenableServoIndex < NUM_SERVO) {
    int ch = WAKEUP_ORDER[reenableServoIndex];
    writeServoPWM(ch, currentAngle[ch]);  // Energize next channel at its current angle
    reenableServoIndex++;
  }

  if (reenableServoIndex >= NUM_SERVO) {
    reenablingServos = false;       // All 6 channels are now active -> allow smooth servo stepping
    lastServoMoveTime = millis();   // Reset smooth step timer cleanly right as re-enable finishes
    Serial.println("Servos ENABLED (OE = LOW, Staggered Sync Complete)");
  }
}

// Disable PCA9685 PWM Outputs Immediately (OE = HIGH + Full-OFF)
void disableServos() {
  digitalWrite(PCA_OE_PIN, HIGH);  // Cut hardware OE pin first so all 16 PWM outputs turn off immediately
  for (int i = 0; i < NUM_SERVO; i++) {
    pwm.setPWM(i, 0, PCA_CHANNEL_OFF);  // Clear channel registers to Full-OFF (4096) for clean next re-enable
  }
  reenablingServos = false;  // Cancel any in-progress re-enable stagger
  reenableServoIndex = 0;

  if (servosEnabled) {
    servosEnabled = false;
    Serial.println("Servos DISABLED (OE = HIGH & Channels Full-OFF)");
  }
}

// Check if All 6 Robotic Arm Joints Are Parked at Safe HOME_ANGLES
bool isArmAtSafeRest() {
  for (int i = 0; i < NUM_SERVO; i++) {
    int safeHome = constrain(HOME_ANGLES[i], SERVO_MIN_ANGLE[i], SERVO_MAX_ANGLE[i]);
    if (currentAngle[i] != safeHome) {
      return false;  // At least one joint is away from HOME
    }
  }
  return true;
}

// Non-Blocking Settling & Idle OE Shutdown Manager (Disables PWM Only at HOME to Stop Trembling)
void manageServoIdleOE() {
  if (!servosEnabled) {
    pendingSettleDisable = false;
    return;
  }
  if (reenablingServos) {
    return;  // Never cut OE while channels are still finishing staggered re-enable
  }

  // Only auto-disable OE in IDLE or WAIT_BT when not paused mid-sort and physically parked at HOME
  if (!pausedSortOnDisconnect && (currentState == STATE_IDLE || currentState == STATE_WAIT_BT) && isArmAtSafeRest()) {
    unsigned long idleElapsed = millis() - lastServoActivityTime;
    if (pendingSettleDisable && idleElapsed >= SERVO_SETTLE_DELAY_MS) {
      pendingSettleDisable = false;
      disableServos();  // 500ms post-HOME settling finished -> cut PWM
    } else if (!pendingSettleDisable && idleElapsed >= SERVO_IDLE_TIMEOUT_MS) {
      disableServos();  // 1500ms fallback idle timeout reached at HOME -> cut PWM
    }
  }
}

// Non-Blocking Sequential 1-by-1 Servo Wakeup at Startup (500ms per Servo)
bool wakeupServosNonBlocking() {
  if (millis() - lastServoWakeupTime < SERVO_WAKEUP_INTERVAL) {
    return false;  // Wait 500ms between waking consecutive joints
  }
  lastServoWakeupTime = millis();

  // On the very first step, pull OE LOW while all 16 channels are still Full-OFF (4096) so 0 servos jump
  if (wakeupServoIndex == 0 && !servosEnabled) {
    digitalWrite(PCA_OE_PIN, LOW);
    servosEnabled = true;
    Serial.println("Startup Wakeup -> OE = LOW (Energizing servos 1-by-1 every 500ms)");
  }

  if (wakeupServoIndex < NUM_SERVO) {
    int servoCh = WAKEUP_ORDER[wakeupServoIndex];
    writeServoPWM(servoCh, currentAngle[servoCh]);  // Energize one joint at its HOME angle
    lastServoActivityTime = millis();
    Serial.print("Woke up Servo #");
    Serial.println(servoCh);
    wakeupServoIndex++;
    return false;  // Give the last woken servo a full 500ms interval before wakeup completes
  }

  return true;  // All 6 servos are physically parked at HOME
}

// Copy a 6-Joint Angle Array from src[] into dest[]
void copyAngles(int dest[], const int src[]) {
  for (int i = 0; i < NUM_SERVO; i++) {
    dest[i] = src[i];
  }
}

// Copy and Constrain a 6-Joint Angle Array into targetAngle[]
void setTargetAnglesFromArray(const int angles[]) {
  for (int i = 0; i < NUM_SERVO; i++) {
    targetAngle[i] = constrain(angles[i], SERVO_MIN_ANGLE[i], SERVO_MAX_ANGLE[i]);
  }
}

// Check if Base Must Rotate to HOME While Shoulder or Elbow Is Not Yet at HOME
bool needsLiftBeforeHome() {
  int safeHomeBase = constrain(HOME_ANGLES[0], SERVO_MIN_ANGLE[0], SERVO_MAX_ANGLE[0]);
  int safeHomeShoulder = constrain(HOME_ANGLES[1], SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
  int safeHomeElbow = constrain(HOME_ANGLES[2], SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
  return (currentAngle[0] != safeHomeBase) && (currentAngle[1] != safeHomeShoulder || currentAngle[2] != safeHomeElbow);
}

// Safe Two-Phase Return to HOME (Moves Shoulder & Elbow to HOME Before Rotating Base)
void startSafeReturnHome() {
  if (needsLiftBeforeHome()) {
    homingLiftPending = true;
    copyAngles(targetAngle, currentAngle);  // Freeze Base, Wrists, and Gripper during Phase 1 lift
    targetAngle[1] = constrain(HOME_ANGLES[1], SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
    targetAngle[2] = constrain(HOME_ANGLES[2], SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
    Serial.println("Safe Home Started -> Moving Shoulder & Elbow to HOME First...");
  } else {
    homingLiftPending = false;
    setTargetAnglesFromArray(HOME_ANGLES);  // Base is already aligned (or arm already lifted) -> move directly to HOME
  }
}

// Prepare Timers, Trigger Staggered OE Re-Enable, and Transition into STATE_MOVING
void enterMovingState() {
  pendingSettleDisable = false;   // Cancel any pending idle OE shutdown
  startEnableServos();            // Ensure PCA9685 outputs are enabled (staggered if waking from idle)
  lastServoMoveTime = millis();   // Reset smooth 30ms step timer
  currentState = STATE_MOVING;
}

// Smooth Sequential Servo Movement (1 Degree per 30ms, Moving One Servo at a Time)
bool updateServoSmooth() {
  if (!servosEnabled) {
    startEnableServos();  // Safety net: start staggered OE enable if outputs were disabled
  }
  if (reenablingServos) {
    return false;  // Do not step any servo until all 6 channels finish staggered re-enabling
  }

  // Wait 200ms stability pause after one joint reaches target before starting the next joint
  if (waitingServoSwitch) {
    if (millis() - lastServoSwitchTime < SERVO_SWITCH_DELAY) {
      return false;
    }
    waitingServoSwitch = false;
  }

  // Step at most 1 degree every SERVO_STEP_INTERVAL (30ms)
  if (millis() - lastServoMoveTime < SERVO_STEP_INTERVAL) {
    return false;
  }
  lastServoMoveTime = millis();

  for (int i = 0; i < NUM_SERVO; i++) {
    if (currentAngle[i] != targetAngle[i]) {
      // Step 1 degree toward target angle
      if (currentAngle[i] < targetAngle[i]) {
        currentAngle[i]++;
      } else {
        currentAngle[i]--;
      }

      writeServoPWM(i, currentAngle[i]);  // Update PCA9685 pulse for this joint
      lastServoActivityTime = millis();

      // If this joint just reached its target and another joint still needs to move, trigger 200ms switch pause
      if (SERVO_SWITCH_DELAY > 0 && currentAngle[i] == targetAngle[i]) {
        for (int j = i + 1; j < NUM_SERVO; j++) {
          if (currentAngle[j] != targetAngle[j]) {
            waitingServoSwitch = true;
            lastServoSwitchTime = millis();
            break;
          }
        }
      }
      return false;  // Move ONLY ONE servo at any given moment
    }
  }
  return true;  // All 6 servos have reached targetAngle[]
}

// Multi-Step Sorting Sequence Controller (Handles BOTH Manual Sorting & Automatic 1D X-Line Sorting)
bool updateSortingSequence() {
  if (!updateServoSmooth()) {
    return false;  // Keep stepping smoothly until all joints reach the current step's targets
  }

  // Wait SORT_RELEASE_DELAY (1500ms) after opening gripper, or SORT_STEP_DELAY (300ms) between other sorting steps for mechanical stability
  unsigned long currentStepDelay = (currentSortStep == SORT_RELEASE) ? SORT_RELEASE_DELAY : SORT_STEP_DELAY;
  if (currentSortStep != SORT_RETURN_HOME && currentSortStep != SORT_NONE && currentStepDelay > 0) {
    if (!waitingSortStepDelay) {
      waitingSortStepDelay = true;
      sortStepDelayStartTime = millis();
      return false;
    }
    if (millis() - sortStepDelayStartTime < currentStepDelay) {
      return false;
    }
    waitingSortStepDelay = false;
  }

  // Current sorting step finished -> advance to the next step
  switch (currentSortStep) {

    // ---------- MANUAL SORTING PRE-STEPS ----------
    case SORT_PREPARE_OPEN:
      if (needsLiftBeforeHome()) {
        Serial.println("Pre-Step Done (Gripper Opened) -> Lifting Arm Clear Before Moving to HOME...");
        currentSortStep = SORT_PREPARE_LIFT;
        copyAngles(targetAngle, currentAngle);
        targetAngle[1] = constrain(HOME_ANGLES[1], SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
        targetAngle[2] = constrain(HOME_ANGLES[2], SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
      } else {
        Serial.println("Pre-Step Done (Gripper Opened) -> Moving to HOME...");
        currentSortStep = SORT_PREPARE_HOME;
        setTargetAnglesFromArray(HOME_ANGLES);
      }
      return false;

    case SORT_PREPARE_LIFT:
      Serial.println("Pre-Step Done (Lifted Clear) -> Moving to HOME...");
      currentSortStep = SORT_PREPARE_HOME;
      setTargetAnglesFromArray(HOME_ANGLES);
      return false;

    case SORT_PREPARE_HOME:
      Serial.println("Pre-Step Done (At HOME) -> Step 1: Grabbing Object...");
      currentSortStep = SORT_GRAB;
      targetAngle[5] = constrain(GRIPPER_CLOSE_ANGLE, SERVO_MIN_ANGLE[5], SERVO_MAX_ANGLE[5]);
      return false;

    // ---------- AUTO: 1D X-LINE APPROACH STEPS (Shoulder 25 -> Elbow 0 -> Base -> Shoulder 70 -> Elbow 25 -> Grab) ----------
    case SORT_AUTO_OPEN_GRIP:  // Pre-Step finished (Gripper opened) -> Start A1: Lift Shoulder to 25
      Serial.println("Auto Pre-Step Done (Gripper Opened) -> Step A1: Moving Shoulder to 25...");
      currentSortStep = SORT_AUTO_LIFT_SHOULDER;
      copyAngles(targetAngle, currentAngle);
      targetAngle[1] = constrain(AUTO_LIFT_SHOULDER_ANGLE, SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
      return false;

    case SORT_AUTO_LIFT_SHOULDER:  // Step A1 finished (Shoulder at 25) -> Step A2: Move Elbow to 0
      Serial.println("Auto Step A1 Done (Shoulder=25) -> Step A2: Moving Elbow to 0...");
      currentSortStep = SORT_AUTO_LIFT_ELBOW;
      copyAngles(targetAngle, currentAngle);
      targetAngle[2] = constrain(AUTO_LIFT_ELBOW_ANGLE, SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
      return false;

    case SORT_AUTO_LIFT_ELBOW:  // Step A2 finished (Elbow at 0) -> Step A3: Rotate Base to target X angle
      Serial.print("Auto Step A2 Done (Elbow=0) -> Step A3: Rotating Base to ");
      Serial.println(autoTargetBaseAngle);
      currentSortStep = SORT_AUTO_BASE_TO_OBJ;
      copyAngles(targetAngle, currentAngle);
      targetAngle[0] = constrain(autoTargetBaseAngle, SERVO_MIN_ANGLE[0], SERVO_MAX_ANGLE[0]);
      targetAngle[3] = constrain(HOME_ANGLES[3], SERVO_MIN_ANGLE[3], SERVO_MAX_ANGLE[3]);  // Keep Wrist Roll aligned with HOME
      targetAngle[4] = constrain(HOME_ANGLES[4], SERVO_MIN_ANGLE[4], SERVO_MAX_ANGLE[4]);  // Keep Wrist Pitch aligned with HOME
      return false;

    case SORT_AUTO_BASE_TO_OBJ:  // Step A3 finished (Base aimed at X) -> Step A4: Lower Shoulder to 70
      Serial.println("Auto Step A3 Done (Base Aligned) -> Step A4: Moving Shoulder to 70...");
      currentSortStep = SORT_AUTO_LOWER_SHOULDER;
      copyAngles(targetAngle, currentAngle);
      targetAngle[1] = constrain(AUTO_PICK_SHOULDER_ANGLE, SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
      return false;

    case SORT_AUTO_LOWER_SHOULDER:  // Step A4 finished (Shoulder at 70) -> Step A5: Move Elbow to 25
      Serial.println("Auto Step A4 Done (Shoulder=70) -> Step A5: Moving Elbow to 25...");
      currentSortStep = SORT_AUTO_LOWER_ELBOW;
      copyAngles(targetAngle, currentAngle);
      targetAngle[2] = constrain(AUTO_PICK_ELBOW_ANGLE, SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
      return false;

    case SORT_AUTO_LOWER_ELBOW:  // Step A5 finished (Elbow at 25 around object) -> Step 1: Close Gripper!
      Serial.println("Auto Step A5 Done (Elbow=25) -> Step 1: Grabbing Object...");
      currentSortStep = SORT_GRAB;
      copyAngles(targetAngle, currentAngle);
      targetAngle[5] = constrain(GRIPPER_CLOSE_ANGLE, SERVO_MIN_ANGLE[5], SERVO_MAX_ANGLE[5]);
      return false;

    // ---------- AUTO: SAFE RETURN TO HOME BASE WHILE HOLDING OBJECT (Shoulder 25 -> Elbow 0 -> Base 130) ----------
    case SORT_AUTO_RETURN_SHOULDER:  // Step A6 finished (Lifted object at Shoulder=25) -> Step A7: Move Elbow to 0
      Serial.println("Auto Step A6 Done (Lifted Shoulder=25) -> Step A7: Moving Elbow to 0...");
      currentSortStep = SORT_AUTO_RETURN_ELBOW;
      copyAngles(targetAngle, currentAngle);
      targetAngle[2] = constrain(AUTO_LIFT_ELBOW_ANGLE, SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
      return false;

    case SORT_AUTO_RETURN_ELBOW:  // Step A7 finished (Elbow=0) -> Step A8: Rotate Base back to HOME (130) while holding object
      Serial.println("Auto Step A7 Done (Elbow=0) -> Step A8: Returning Base to HOME (130) with Object...");
      currentSortStep = SORT_AUTO_RETURN_BASE;
      copyAngles(targetAngle, currentAngle);
      targetAngle[0] = constrain(HOME_ANGLES[0], SERVO_MIN_ANGLE[0], SERVO_MAX_ANGLE[0]);
      return false;

    case SORT_AUTO_RETURN_BASE:  // Step A8 finished (Back at HOME Base=130 holding object) -> Rotate Base to 170 before Bin Sorting!
      Serial.println("Auto Step A8 Done (At HOME Base) -> Rotating Base to 170 Before Bin Sorting...");
      currentSortStep = SORT_BASE_BEFORE_BIN;
      targetAngle[0] = constrain(170, SERVO_MIN_ANGLE[0], SERVO_MAX_ANGLE[0]);
      return false;

    // ---------- SHARED SORTING STEPS (Used by BOTH Manual Sorting & Automatic Sorting) ----------
    case SORT_GRAB: {
      int safeHomeBase = constrain(HOME_ANGLES[0], SERVO_MIN_ANGLE[0], SERVO_MAX_ANGLE[0]);
      // In Auto Mode, if Base is away from HOME (130), lift object safely and return Base to HOME first before over-the-back bin sort
      if (isAutoSortingTask && currentAngle[0] != safeHomeBase) {
        Serial.println("Sort Step 1 Done (Grabbed) -> Auto Step A6: Lifting Shoulder to 25 Before Returning Base to HOME...");
        currentSortStep = SORT_AUTO_RETURN_SHOULDER;
        copyAngles(targetAngle, currentAngle);
        targetAngle[1] = constrain(AUTO_LIFT_SHOULDER_ANGLE, SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
      } else {
        Serial.println("Sort Step 1 Done (Grabbed) -> Rotating Base to 170 Before Bin Sorting...");
        currentSortStep = SORT_BASE_BEFORE_BIN;
        targetAngle[0] = constrain(170, SERVO_MIN_ANGLE[0], SERVO_MAX_ANGLE[0]);
      }
      return false;
    }

    case SORT_BASE_BEFORE_BIN:
      Serial.println("Sort Step 2 Done (Base at 170) -> Moving Elbow to Bin Angle...");
      currentSortStep = SORT_BIN_ELBOW;
      targetAngle[2] = constrain(activeBinAngles[2], SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
      return false;

    case SORT_BIN_ELBOW:
      Serial.println("Sort Step 3 Done (Elbow Ready) -> Moving Shoulder to Bin Angle...");
      currentSortStep = SORT_BIN_SHOULDER;
      targetAngle[1] = constrain(activeBinAngles[1], SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
      return false;

    case SORT_BIN_SHOULDER:
      Serial.println("Sort Step 4 Done (Shoulder Ready) -> Rotating Base to Target Bin...");
      currentSortStep = SORT_TO_BIN;
      setTargetAnglesFromArray(activeBinAngles);
      return false;

    case SORT_TO_BIN:
      Serial.println("Sort Step 5 Done (At Bin) -> Releasing Object...");
      currentSortStep = SORT_RELEASE;
      targetAngle[5] = constrain(GRIPPER_OPEN_ANGLE, SERVO_MIN_ANGLE[5], SERVO_MAX_ANGLE[5]);
      return false;

    case SORT_RELEASE:
      Serial.println("Sort Step 6 Done (Released) -> Rotating Base to 170 Before Returning HOME...");
      currentSortStep = SORT_BASE_BEFORE_HOME;
      targetAngle[0] = constrain(170, SERVO_MIN_ANGLE[0], SERVO_MAX_ANGLE[0]);
      return false;

    case SORT_BASE_BEFORE_HOME:
      Serial.println("Sort Step 7 Done (Base at 170) -> Moving Shoulder & Elbow to HOME...");
      currentSortStep = SORT_LIFT_AFTER_RELEASE;
      targetAngle[1] = constrain(HOME_ANGLES[1], SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
      targetAngle[2] = constrain(HOME_ANGLES[2], SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
      return false;

    case SORT_LIFT_AFTER_RELEASE:
      Serial.println("Sort Step 8 Done (Shoulder & Elbow at HOME) -> Returning Remaining Servos to HOME...");
      currentSortStep = SORT_RETURN_HOME;
      setTargetAnglesFromArray(HOME_ANGLES);
      return false;

    case SORT_RETURN_HOME:
      Serial.println("Sorting Cycle Finished -> Back at HOME!");
      currentSortStep = SORT_NONE;
      return true;

    default:
      currentSortStep = SORT_NONE;
      return true;
  }
}


// Bluetooth Classic, LED & Command Parser Functions

// Initialize Bluetooth Classic (SPP) Server
void setupBT() {
  SerialBT.begin(BT_DEVICE_NAME);  // Start Bluetooth SPP under device name "SFRA_ESP"
  isBtStarted = true;
  Serial.println("Bluetooth Classic Ready -> Device Name: " BT_DEVICE_NAME);
}

// Non-Blocking Read & Priority Handling for Incoming Bluetooth Classic Data
void readBTData() {
  if (!deviceConnected) {
    btRxBuffer = "";       // Clear partial characters whenever disconnected
    btRxOverflow = false;
    return;
  }

  bool commandReady = false;

  // Read all currently buffered bytes from Bluetooth SPP without blocking
  while (SerialBT.available()) {
    char c = SerialBT.read();
    if (c == '\n' || c == '\r') {
      if (btRxBuffer.length() > 0 || btRxOverflow) {
        commandReady = true;  // End-of-line reached -> process accumulated command
        break;
      }
    } else if (c >= 32 && c <= 126) {
      // Accept printable ASCII up to 63 characters to prevent buffer overflow
      if (btRxBuffer.length() < 63) {
        btRxBuffer += c;
      } else {
        btRxOverflow = true;
      }
      lastBtCharTime = millis();  // Reset character timeout timer
    }
  }

  // Fallback for mobile apps sending commands without '\r' or '\n': flush after 150ms of silence
  if (!commandReady && (btRxBuffer.length() > 0 || btRxOverflow) && (millis() - lastBtCharTime >= BT_RX_TIMEOUT)) {
    commandReady = true;
  }

  if (commandReady) {
    // Reject commands that exceeded the 63-byte buffer limit
    if (btRxOverflow) {
      btRxBuffer = "";
      btRxOverflow = false;
      sendBTMessage("ERROR, Cmd Too Long");
      Serial.println("Error: Bluetooth Command Exceeded 63 Bytes -> Rejected");
      return;
    }

    String rxValue = btRxBuffer;
    btRxBuffer = "";
    rxValue.trim();  // Strip leading/trailing spaces

    if (rxValue.length() > 0) {
      // Priority 1: Emergency Stop ('E' or 'STOP') preempts any running state immediately
      if (rxValue.equalsIgnoreCase("E") || rxValue.equalsIgnoreCase("STOP")) {
        emergencyStopFlag = true;
        clearEmergencyFlag = false;
        Serial.println("!!!EMERGENCY STOP COMMAND RECEIVED!!!");
      }
      // Priority 2: Emergency Unlock ('CLEAR' or 'CLEAR EMERGENCY')
      else if (rxValue.equalsIgnoreCase("CLEAR EMERGENCY") || rxValue.equalsIgnoreCase("CLEAR")) {
        clearEmergencyFlag = true;
        Serial.println(">>>CLEAR EMERGENCY COMMAND RECEIVED<<<");
      }
      // Normal mode/motion command -> pass to FSM
      else {
        receivedCommand = rxValue;
        newCommandReceived = true;
        Serial.print("Received from Mobile: ");
        Serial.println(rxValue);
      }
    }
  }
}

// Send Feedback Message to Mobile App via Bluetooth Classic
void sendBTMessage(String message) {
  if (isBtStarted && deviceConnected) {
    SerialBT.print(message + "\r\n");  // Append CRLF expected by Mobile App parser
  }
}

// Non-Blocking Status LED Indicator on GPIO2
void updateStatusLED() {
  if (deviceConnected) {
    digitalWrite(STATUS_LED_PIN, HIGH);  // Solid ON when Bluetooth client is connected
  } else if (millis() - lastLedBlinkTime >= LED_BLINK_INTERVAL) {
    lastLedBlinkTime = millis();
    ledState = !ledState;                // Toggle LED every 500ms while waiting for connection
    digitalWrite(STATUS_LED_PIN, ledState);
  }
}

// Parse Incoming "servo:angle" CSV Command for Manual Joint Control (e.g., "0:90,2:45")
bool parseCommand(String cmd) {
  cmd.trim();
  if (cmd.length() == 0 || cmd.endsWith(",")) {
    return false;  // Reject empty strings or trailing commas
  }

  // Stage changes in tempTarget[] so a bad second pair never partially updates targetAngle[]
  int tempTarget[NUM_SERVO];
  copyAngles(tempTarget, targetAngle);

  int startIndex = 0;
  while (startIndex < cmd.length()) {
    int commaIndex = cmd.indexOf(',', startIndex);
    String pair;

    // Slice out the next "servo:angle" token
    if (commaIndex == -1) {
      pair = cmd.substring(startIndex);
      startIndex = cmd.length();
    } else {
      pair = cmd.substring(startIndex, commaIndex);
      startIndex = commaIndex + 1;
    }

    pair.trim();
    int colonIndex = pair.indexOf(':');
    if (colonIndex == -1) {
      return false;  // Missing ':' separator
    }

    String servoStr = pair.substring(0, colonIndex);
    String angleStr = pair.substring(colonIndex + 1);
    servoStr.trim();
    angleStr.trim();

    if (servoStr.length() == 0 || angleStr.length() == 0) {
      return false;  // Missing servo index or angle value
    }

    // Require numeric digits only (reject letters, signs, or garbage characters)
    for (unsigned int i = 0; i < servoStr.length(); i++) {
      if (!isDigit(servoStr[i])) return false;
    }
    for (unsigned int i = 0; i < angleStr.length(); i++) {
      if (!isDigit(angleStr[i])) return false;
    }

    int servoIdx = servoStr.toInt();
    int angleVal = angleStr.toInt();

    // Validate servo channel (0..5) and per-joint mechanical angle bounds
    if (servoIdx < 0 || servoIdx >= NUM_SERVO || angleVal < SERVO_MIN_ANGLE[servoIdx] || angleVal > SERVO_MAX_ANGLE[servoIdx]) {
      return false;
    }

    tempTarget[servoIdx] = angleVal;
  }

  copyAngles(targetAngle, tempTarget);  // Commit validated angles atomically
  return true;
}

// Strict Hierarchical Command & Mode Dispatcher
// Returns: 0 = Invalid Command or Wrong Mode | 1 = Mode Changed (No Motion) | 2 = Valid Motion or Sorting Started
int processIncomingCommand(String cmd) {
  cmd.trim();
  cmd.toUpperCase();  // Normalize to uppercase so commands match case-insensitively

  if (cmd.length() == 0) {
    return 0;
  }

  // Global Exit / Back Navigation Commands (Work from any active sub-mode)
  if (cmd == "0" || cmd == "EXIT") {
    currentMode = MODE_STANDBY;
    sendBTMessage("MODE:STANDBY");
    Serial.println("Switched Mode -> MODE_STANDBY");
    return 1;
  }
  if (cmd == "BACK") {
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

  // Enforce Strict Hierarchical Mode Flow: STANDBY -> ('M' -> MANUAL_MENU -> '1'/'2') OR ('A' -> AUTO_SORT)
  switch (currentMode) {

    // Level 1: Main Standby Menu (Must receive 'M' for Manual or 'A' for Automatic)
    case MODE_STANDBY:
      if (cmd == "M" || cmd == "MANUAL") {
        currentMode = MODE_MANUAL_MENU;
        sendBTMessage("MODE:MANUAL_MENU");
        Serial.println("Entered Manual Mode -> Waiting for Sub-Mode ('1' Arm Control or '2' Manual Sort)");
        return 1;
      }
      // AUTO: Enter Automatic AI Sorting Mode directly when 'A' or 'AUTO' is received
      else if (cmd == "A" || cmd == "AUTO") {
        currentMode = MODE_AUTO_SORT;     // Switch to Automatic Sorting Mode
        sendBTMessage("MODE:AUTO_SORT");  // Confirm mode switch to Mobile App
        Serial.println("Entered Automatic Mode -> Waiting for 'LETTER,X' (e.g., R,4.5 or R,-3.0)");
        return 1;
      }
      return 0;

    // Level 2: Inside Manual Mode Menu (Choose '1' Arm Control or '2' Manual Sorting)
    case MODE_MANUAL_MENU:
      if (cmd == "1" || cmd == "ARM") {
        currentMode = MODE_ARM_CONTROL;
        sendBTMessage("MODE:ARM_CONTROL");
        Serial.println("Entered Sub-Mode 1 -> Robotic Arm Control");
        return 1;
      } else if (cmd == "2" || cmd == "SORT") {
        currentMode = MODE_MANUAL_SORT;
        sendBTMessage("MODE:MANUAL_SORT");
        Serial.println("Entered Sub-Mode 2 -> Manual Sorting");
        return 1;
      }
      return 0;

    // Level 3A: Robotic Arm Control Sub-Mode (Accepts "0:90,1:45" or "H"/"HOME")
    case MODE_ARM_CONTROL:
      if (cmd == "H" || cmd == "HOME") {
        isSortingTask = false;
        isAutoSortingTask = false;
        currentSortStep = SORT_NONE;
        startSafeReturnHome();
        return 2;
      }
      if (parseCommand(cmd)) {
        isSortingTask = false;
        isAutoSortingTask = false;
        currentSortStep = SORT_NONE;
        homingLiftPending = false;
        return 2;
      }
      return 0;

    // Level 3B: Manual Sorting Sub-Mode (Accepts 3-Bin Sorting Letters or "H"/"HOME")
    case MODE_MANUAL_SORT: {
      if (cmd == "H" || cmd == "HOME") {
        isSortingTask = false;
        isAutoSortingTask = false;
        currentSortStep = SORT_NONE;
        startSafeReturnHome();
        return 2;
      }

      // Check Bin 1 Letters: Red ('R'), Square ('S'), Paper ('P')
      if (cmd == "R" || cmd == "S" || cmd == "P") {
        copyAngles(activeBinAngles, BIN1_ANGLES);
        Serial.println("Target Selected -> BIN 1 (Red / Square / Paper)");
      }
      // Check Bin 2 Letters: Blue ('B'), Triangle ('T'), Plastic ('L')
      else if (cmd == "B" || cmd == "T" || cmd == "L") {
        copyAngles(activeBinAngles, BIN2_ANGLES);
        Serial.println("Target Selected -> BIN 2 (Blue / Triangle / Plastic)");
      }
      // Check Bin 3 Letters: Green ('G'), Circle ('C'), Metal ('Z')
      else if (cmd == "G" || cmd == "C" || cmd == "Z") {
        copyAngles(activeBinAngles, BIN3_ANGLES);
        Serial.println("Target Selected -> BIN 3 (Green / Circle / Metal)");
      } else {
        return 0;
      }

      // Initialize the Sorting Sequence safely based on the arm's starting posture
      isSortingTask = true;
      isAutoSortingTask = false;  // Manual Sorting (not Auto X-line)
      homingLiftPending = false;
      waitingServoSwitch = false;
      waitingSortStepDelay = false;

      int safeGripperOpen = constrain(GRIPPER_OPEN_ANGLE, SERVO_MIN_ANGLE[5], SERVO_MAX_ANGLE[5]);
      if (isArmAtSafeRest()) {
        // Already at HOME with gripper open -> grab the object directly
        currentSortStep = SORT_GRAB;
        setTargetAnglesFromArray(HOME_ANGLES);
        targetAngle[5] = constrain(GRIPPER_CLOSE_ANGLE, SERVO_MIN_ANGLE[5], SERVO_MAX_ANGLE[5]);
      } else if (currentAngle[5] != safeGripperOpen) {
        // Away from HOME with closed gripper -> open gripper in place first
        currentSortStep = SORT_PREPARE_OPEN;
        copyAngles(targetAngle, currentAngle);
        targetAngle[5] = safeGripperOpen;
      } else if (needsLiftBeforeHome()) {
        // Away from HOME and Base must rotate -> lift Shoulder & Elbow to HOME first
        currentSortStep = SORT_PREPARE_LIFT;
        copyAngles(targetAngle, currentAngle);
        targetAngle[1] = constrain(HOME_ANGLES[1], SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
        targetAngle[2] = constrain(HOME_ANGLES[2], SERVO_MIN_ANGLE[2], SERVO_MAX_ANGLE[2]);
      } else {
        // Gripper open and no pre-lift required -> move directly to HOME first
        currentSortStep = SORT_PREPARE_HOME;
        setTargetAnglesFromArray(HOME_ANGLES);
      }
      return 2;
    }

    // AUTO: Level 2B - Automatic AI Sorting Mode (Accepts "LETTER,X" or "LETTER,X,Y" or "H"/"HOME")
    case MODE_AUTO_SORT: {
      if (cmd == "H" || cmd == "HOME") {  // Allow returning HOME safely inside Auto Mode
        isSortingTask = false;
        isAutoSortingTask = false;
        currentSortStep = SORT_NONE;
        startSafeReturnHome();
        return 2;
      }

      char itemLetter = '\0';  // Will hold the parsed sorting letter (e.g., 'R')
      float itemX = 0.0f;      // Will hold the parsed X distance in cm

      // Step 1: Parse and validate incoming "LETTER,X" (or "LETTER,X,Y") message
      if (!parseAutoCommand(cmd, itemLetter, itemX)) {
        return 0;  // Invalid format -> sends "ERROR, Try again"
      }

      // Step 2: Validate the letter and load its target bin (BIN1, BIN2, or BIN3)
      if (!selectBinByLetter(itemLetter)) {
        return 0;  // Unrecognized sorting letter -> sends "ERROR, Try again"
      }

      // Step 3: Store X and calculate target Base angle along the 1D X-line
      autoTargetX = itemX;
      if (!calculateAutoBaseAngle(autoTargetX, autoTargetBaseAngle)) {
        sendBTMessage("ERROR:OUT_OF_REACH");  // Tell Mobile App this X position exceeds Base servo limits
        Serial.println("[AUTO REJECTED] Target X is OUT OF REACH (exceeds Base limits)!");
        return 1;  // Return 1 so FSM stays in IDLE without sending a duplicate "ERROR, Try again"
      }

      // Step 4: Start the 1D X-Line Automatic Sorting Sequence!
      // Sequence from HOME: Shoulder(25) -> Elbow(0) -> Base(autoTargetBaseAngle) -> Shoulder(70) -> Elbow(25) -> Grab -> Return HOME Base -> Base(170) -> Sort to Bin
      isSortingTask = true;
      isAutoSortingTask = true;
      homingLiftPending = false;
      waitingServoSwitch = false;
      waitingSortStepDelay = false;

      int safeGripperOpen = constrain(GRIPPER_OPEN_ANGLE, SERVO_MIN_ANGLE[5], SERVO_MAX_ANGLE[5]);
      if (currentAngle[5] != safeGripperOpen) {  // Safety Pre-Step: Open gripper first if it was left closed
        currentSortStep = SORT_AUTO_OPEN_GRIP;
        copyAngles(targetAngle, currentAngle);
        targetAngle[5] = safeGripperOpen;
        Serial.println("Auto Sort Started -> Pre-Step: Opening Gripper First...");
      } else {  // Normal start from HOME (Gripper already open) -> Step A1: Shoulder to 25
        currentSortStep = SORT_AUTO_LIFT_SHOULDER;
        copyAngles(targetAngle, currentAngle);
        targetAngle[1] = constrain(AUTO_LIFT_SHOULDER_ANGLE, SERVO_MIN_ANGLE[1], SERVO_MAX_ANGLE[1]);
        Serial.println("Auto Sort Started -> Step A1: Moving Shoulder to 25...");
      }

      return 2;  // Return 2 so FSM enters STATE_MOVING, enables OE, and sends "SORTING..."
    }

    default:
      return 0;
  }
}

// AUTO Function 1: Verify that a piece of text is a valid decimal number (handles '-', '.', and digits)
bool isValidFloatString(String s) {
  s.trim();                           // Remove any accidental spaces around the number
  if (s.length() == 0) return false;  // Reject empty text

  bool hasDigit = false;  // Must contain at least one real digit (0-9)
  bool hasDot = false;    // Allow at most ONE decimal point ('.')

  for (unsigned int i = 0; i < s.length(); i++) {
    char c = s[i];  // Read one character at a time
    if (i == 0 && (c == '-' || c == '+')) {
      continue;  // A minus or plus sign is ONLY allowed as the very first character (e.g., "-4.5")
    } else if (c == '.') {
      if (hasDot) return false;  // Reject if there is a second dot (like "4.5.2")
      hasDot = true;             // Mark that we saw the decimal point
    } else if (isDigit(c)) {
      hasDigit = true;  // Valid digit found
    } else {
      return false;  // Reject any weird letter or symbol (like "4a" or "12cm")
    }
  }
  return hasDigit;  // Return true ONLY if we saw at least one digit (rejects "-" or "." alone)
}

// AUTO Function 2: Shared helper to load BIN1, BIN2, or BIN3 angles for Automatic Mode
bool selectBinByLetter(char letter) {
  // Bin 1: Red ('R'), Square ('S'), Paper ('P')
  if (letter == 'R' || letter == 'S' || letter == 'P') {
    copyAngles(activeBinAngles, BIN1_ANGLES);  // Copy Bin 1 angles into activeBinAngles
    Serial.println("Target Selected -> BIN 1 (Red / Square / Paper)");
    return true;
  }
  // Bin 2: Blue ('B'), Triangle ('T'), Plastic ('L')
  else if (letter == 'B' || letter == 'T' || letter == 'L') {
    copyAngles(activeBinAngles, BIN2_ANGLES);  // Copy Bin 2 angles into activeBinAngles
    Serial.println("Target Selected -> BIN 2 (Blue / Triangle / Plastic)");
    return true;
  }
  // Bin 3: Green ('G'), Circle ('C'), Metal ('Z')
  else if (letter == 'G' || letter == 'C' || letter == 'Z') {
    copyAngles(activeBinAngles, BIN3_ANGLES);  // Copy Bin 3 angles into activeBinAngles
    Serial.println("Target Selected -> BIN 3 (Green / Circle / Metal)");
    return true;
  }
  return false;  // Unknown letter -> reject
}

// AUTO Function 3: Split & Validate Automatic Mode Message "LETTER,X" (also accepts "LETTER,X,Y" and ignores Y)
bool parseAutoCommand(String cmd, char &outLetter, float &outX) {
  int firstComma = cmd.indexOf(',');   // Position of first comma
  if (firstComma == -1) return false;  // Missing first comma -> invalid

  int secondComma = cmd.indexOf(',', firstComma + 1);  // Optional second comma if app sends "LETTER,X,Y"
  String letterStr = cmd.substring(0, firstComma);
  String xStr;

  if (secondComma == -1) {
    // Format 1: "LETTER,X" (e.g., "R,-3.5")
    xStr = cmd.substring(firstComma + 1);
  } else {
    // Format 2: "LETTER,X,Y" -> reject if there is a 3rd comma, validate Y is numeric, then ignore Y
    if (cmd.indexOf(',', secondComma + 1) != -1) return false;
    xStr = cmd.substring(firstComma + 1, secondComma);
    String yStr = cmd.substring(secondComma + 1);
    if (!isValidFloatString(yStr)) return false;
  }

  letterStr.trim();
  xStr.trim();

  // Check Piece 1: Must be exactly 1 character (like "R")
  if (letterStr.length() != 1) return false;

  // Check Piece 2: X must be a valid decimal number
  if (!isValidFloatString(xStr)) return false;

  outLetter = letterStr[0];
  outX = xStr.toFloat();
  return true;
}

// AUTO Function 4: Convert Camera X (cm) along the fixed Y-line into a safe Base Servo Angle (0..180)
bool calculateAutoBaseAngle(float appX, int &outBaseAngle) {
  // Shift X from Camera Origin (0,0) to Robot Base Center
  float robotX = ORIGIN_OFFSET_X + appX;

  // Safety Check 1: Placement line distance must be strictly in front of Base (> 1 cm)
  if (ORIGIN_OFFSET_Y <= 1.0f) {
    Serial.println("Auto Fail: ORIGIN_OFFSET_Y must be > 1.0 cm!");
    return false;
  }

  // Calculate base rotation angle from straight forward (+Y) using trigonometry
  float baseOffsetDeg = atan2(robotX, ORIGIN_OFFSET_Y) * (180.0f / PI);

  // Apply proportional scale factor (makes Base rotate more if > 1.0f)
  baseOffsetDeg *= BASE_ANGLE_SCALE;

  // Apply optional fixed backlash boost in the direction of X (only when clearly away from X = 0)
  if (robotX > 0.5f) {
    baseOffsetDeg += BASE_EXTRA_DEG;
  } else if (robotX < -0.5f) {
    baseOffsetDeg -= BASE_EXTRA_DEG;
  }

  int computedBase = (int)round(BASE_CENTER_ANGLE + BASE_DIR * baseOffsetDeg);

  Serial.print("[AUTO X->Base] AppX=");
  Serial.print(appX);
  Serial.print(" cm | RobotX=");
  Serial.print(robotX);
  Serial.print(" cm | LineY=");
  Serial.print(ORIGIN_OFFSET_Y);
  Serial.print(" cm | FinalOffsetDeg=");
  Serial.print(baseOffsetDeg);
  Serial.print(" | BaseAngle=");
  Serial.println(computedBase);

  // Safety Check 2: Ensure computed Base angle stays within mechanical limits [SERVO_MIN_ANGLE[0]..SERVO_MAX_ANGLE[0]]
  if (computedBase < SERVO_MIN_ANGLE[0] || computedBase > SERVO_MAX_ANGLE[0]) {
    Serial.print("Auto Fail: Base angle (");
    Serial.print(computedBase);
    Serial.print(") outside safe range [");
    Serial.print(SERVO_MIN_ANGLE[0]);
    Serial.print("..");
    Serial.print(SERVO_MAX_ANGLE[0]);
    Serial.println("]");
    return false;
  }

  outBaseAngle = computedBase;
  return true;
}