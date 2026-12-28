import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../ui/app_design_tokens.dart';
import '../ui/ui_interaction_coordinator.dart';
import 'app_edge_fade_mask.dart';
import 'app_interaction_feedback.dart';
import 'interaction_effects.dart';

export 'interaction_effects.dart' show kAppMotionFast, kAppPlaybackIconDuration;

part 'motion/motion_tokens.dart';
part 'motion/aligned_opacity_transitions.dart';
part 'motion/page_route_transitions.dart';
part 'motion/swipe_indexed_stack.dart';
part 'motion/micro_transitions.dart';
part 'motion/theme_reveal_host.dart';
