// Origami reference capture CLI for Tango parity.
//
//   OrigamiCapture input.origami schedule.json NEW_OUTPUT_DIR [--srgb] [--composited]
//
// Steps the real Origami engine/renderer frame by frame with a controlled
// ITimeProvider, no display link, and writes <index>.rgba and <index>.json.

#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>

#import <Common/DDocument.h>
#import <Common/DRMainColorSpace.h>
#import <Common/DFontManager.h>
#import <DEDevice/DEDeviceInfo.h>
#import <DeviceClient/IDeviceClientFactory.h>
#import <EngineBridge/DEEngineBridge.h>
#import <Model/DEComposition.h>
#import <Model/DELayerHierarchy.h>
#import <Model/DEPatchEditorData.h>
#import <Model/DEPatchGraph.h>
#import <Model/DEPatchIndexPathModel.h>
#import <Model/DEPatchModel.h>
#import <Model/DEPortModel.h>
#import <Model/DEResourceInfo.h>
#import <Model/DEResourceInfo+Utils.h>
#import <Model/DESelectedDevice.h>
#import <Renderer/DRAVPlayerLayer.h>
#import <Renderer/DRAbstractTouch.h>
#import <Renderer/DREvaluator.h>
#import <Renderer/DROffscreenRendererImage.h>
#import <Renderer/DRRenderStateInspector.h>
#import <Renderer/DRRenderer.h>
#import <Renderer/DRRendererEngineBridge.h>
#import <Renderer/DRRendererFactory.h>
#import <Renderer/DeviceClientFactoryImpl.h>
#import <RendererBase/DRImage.h>
#import <RendererBase/DRImageResponse.h>
#import <RendererBase/DRMediaManager.h>
#import <Utils/NSFileWrapper+PathDictionary.h>

#import <Engine/core/engine.h>
#import <Engine/evaluation/ITimeProvider.h>
#import <Engine/evaluator/ITestEvaluator.h>
#import <Engine/evaluation/EvalBuiltinInstance.h>
#import <Engine/evaluation/EvalContainer.h>
#import <Engine/evaluation/EvalContainerInstance.h>
#import <Engine/evaluation/EvalPatchInstance.h>
#import <Engine/evaluation/EvalPort.h>
#import <Engine/execution/ExecBuiltinInstance.h>
#import <Engine/execution/ExecComponentInstance.h>
#import <Engine/execution/ExecPatchContainer.h>
#import <EngineAPI/basic_message_channel.h>
#import <diamond/dispatch/QueueApple.h>
#import <diamond/foundation/audio_metering_info.h>
#import <diamond/foundation/defs.h>
#import <diamond/foundation/ExecPatch.h>
#import <diamond/foundation/Loop.h>
#import <diamond/foundation/LoopUtils.h>
#import <diamond/foundation/Subtypes_generated.h>
#import <diamond/foundation/render_layer.h>
#import <diamond/foundation/render_state.h>
#import <diamond/foundation/timed_asset_info.h>
#import <diamond/foundation/type_info.h>
#import <diamond/foundation/types.h>
#import <diamond/foundation/types_generated.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

using namespace diamond;
using namespace diamond::engine;

namespace {

class CaptureTimeProvider final : public ITimeProvider {
 public:
  TimePoint now() const override { return current_; }

  void setFrameRate(float) override {}

  void advanceNanoseconds(int64_t nanoseconds) {
    current_ += std::chrono::nanoseconds(nanoseconds);
  }

 private:
  TimePoint current_{};
};

struct DeviceFallback {
  const char *key;
  double width;
  double height;
  double scale;
  bool portrait;
};

// Matches xplat/diamond/ViewerCore/ViewerCore/DVDeviceFallbackInfo.cpp.
const DeviceFallback kDeviceFallbacks[] = {
    {"AppleThunderbolt", 2560, 1440, 2, false},
    {"AppleWatch-38mm", 136, 170, 2, true},
    {"AppleWatch-42mm", 156, 195, 2, true},
    {"DellUltraSharpHD", 2560, 1440, 2, false},
    {"DellXPS15", 1920, 1080, 2, false},
    {"GalaxyNote5", 360, 640, 2, true},
    {"GalaxySDuos", 480, 800, 1, true},
    {"GalaxyY", 320, 427, 0.75, true},
    {"GooglePixel", 411, 731, 2.625, true},
    {"GooglePixelXL", 411.4859, 822.85718, 3.5, true},
    {"MacBookPro-15", 1440, 900, 2, false},
    {"MotoE", 360, 640, 1.5, true},
    {"MotoG", 360, 640, 2, true},
    {"Nexus5-3x", 360, 640, 3, true},
    {"Nexus5x", 411, 731, 2.57, true},
    {"Nexus9", 1024, 768, 2, true},
    {"SamsungGalaxyS8", 360, 740, 4, true},
    {"SonyTV", 1280, 720, 1, false},
    {"SonySmartWatch", 213, 213, 1.5, true},
    {"MacWindow", 1440, 900, 2, false},
    {"iPad", 1024, 768, 2, false},
    {"iPadPro", 1366, 1024, 2, false},
    {"iPhone6", 375, 667, 2, true},
    {"iPhone6Plus", 414, 736, 3, true},
    {"iPhone5", 320, 568, 2, true},
    {"iPhoneX", 375, 812, 3, true},
    {"iPhoneXS", 375, 812, 3, true},
    {"iPhoneXS Max", 414, 896, 2, true},
    {"iPhoneXR", 414, 896, 2, true},
    {"iPhone12Pro", 390, 844, 3, true},
    {"iPhone13", 390, 844, 3, true},
    {"iPhone13Pro", 390, 844, 3, true},
    {"iPhone13ProMax", 428, 926, 3, true},
    {"iPhone13Mini", 375, 812, 2.88, true},
};

const DeviceFallback *FindDeviceFallback(NSString *deviceKey)
{
  std::string findKey = deviceKey.length ? deviceKey.UTF8String : "iPhone6";
  std::transform(findKey.begin(), findKey.end(), findKey.begin(), [](unsigned char c) {
    return static_cast<char>(std::tolower(c));
  });
  for (const DeviceFallback &entry : kDeviceFallbacks) {
    std::string key = entry.key;
    std::transform(key.begin(), key.end(), key.begin(), [](unsigned char c) {
      return static_cast<char>(std::tolower(c));
    });
    if (key == findKey) {
      return &entry;
    }
  }
  return nullptr;
}

BOOL IsPlainNumber(id value)
{
  if (![value isKindOfClass:[NSNumber class]]) {
    return NO;
  }
  return CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID();
}

BOOL ReadFiniteNumber(id value, double *out)
{
  if (!IsPlainNumber(value)) {
    return NO;
  }
  const double d = [value doubleValue];
  if (!std::isfinite(d)) {
    return NO;
  }
  if (out) {
    *out = d;
  }
  return YES;
}

BOOL ReadPositiveInteger(id value, uint64_t *out)
{
  if (!IsPlainNumber(value)) {
    return NO;
  }
  const double d = [value doubleValue];
  if (!std::isfinite(d) || d < 1 || std::floor(d) != d || d > 9007199254740992.0) {
    return NO;
  }
  if (out) {
    *out = static_cast<uint64_t>(d);
  }
  return YES;
}

NSString *ErrorString(NSString *message)
{
  return message ?: @"unknown error";
}

int Fail(NSString *message)
{
  fprintf(stderr, "OrigamiCapture: %s\n", ErrorString(message).UTF8String);
  return 1;
}

BOOL CommitAndWait(DEEngineBridge *bridge, NSTimeInterval timeout)
{
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  [bridge commitTransactionWithCompletion:^{
    dispatch_semaphore_signal(semaphore);
  }];
  return dispatch_semaphore_wait(
           semaphore, dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(timeout * NSEC_PER_SEC))) == 0;
}

void CollectContainerNames(DEPatchContainer *container, std::unordered_map<PatchID, std::string> &names)
{
  if (!container) {
    return;
  }
  for (DEPatchInstance *patch in container.patchGraph.patches) {
    NSString *name = patch.name;
    names[patch.identifier] = name.length ? std::string(name.UTF8String) : std::string();
  }
}

void CollectModelNames(DEComposition *composition, std::unordered_map<PatchID, std::string> &names)
{
  if (!composition) {
    return;
  }
  CollectContainerNames(composition.root, names);
  for (DEComponent *component in composition.documentComponents) {
    CollectContainerNames(component, names);
  }
  for (DEExternalComponent *external in composition.externalComponents) {
    if (external.container.component) {
      CollectContainerNames(external.container.component, names);
    }
    [external enumerateAllDirectAndTransitiveDependencies:^DEExternalComponentDependencyTraversalNext(
      DEExternalComponent *dependency) {
      if (dependency.container.component) {
        CollectContainerNames(dependency.container.component, names);
      }
      return DEExternalComponentDependencyTraversalKeepTraversing;
    }];
  }
}

void ResolveScreenSize(
    DEComposition *composition,
    NSDictionary<id, id> *oldEditorData,
    CGSize *outSize,
    NSString **outType,
    NSString **outKey)
{
  double width = 0;
  double height = 0;
  double scale = 0;
  NSString *key = nil;
  NSString *type = nil;

  id selectedSize = oldEditorData[@"selectedScreenSize"];
  if ([selectedSize isKindOfClass:[NSArray class]] && [selectedSize count] >= 2) {
    double w = 0, h = 0;
    if (ReadFiniteNumber(selectedSize[0], &w) && ReadFiniteNumber(selectedSize[1], &h) && w > 0 && h > 0) {
      width = w;
      height = h;
    }
  }
  double s = 0;
  if (ReadFiniteNumber(oldEditorData[@"selectedScreenScale"], &s) && s > 0) {
    scale = s;
  }
  if ([oldEditorData[@"selectedDevice"] isKindOfClass:[NSString class]]) {
    key = oldEditorData[@"selectedDevice"];
  }
  if ([oldEditorData[@"selectedType"] isKindOfClass:[NSString class]]) {
    type = oldEditorData[@"selectedType"];
  }

  DESelectedDevice *selected = composition.root.editorData.selectedDevice;
  if (selected) {
    if (width <= 0 || height <= 0) {
      if (selected.screenSize.width > 0 && selected.screenSize.height > 0) {
        width = selected.screenSize.width;
        height = selected.screenSize.height;
      }
    }
    if (scale <= 0 && selected.screenScale > 0) {
      scale = selected.screenScale;
    }
    if (key.length == 0 && selected.key.length > 0) {
      key = selected.key;
    }
    if (type.length == 0 && selected.deviceType.length > 0) {
      type = selected.deviceType;
    }
  }

  const DeviceFallback *fallback = FindDeviceFallback(key);
  if (width <= 0 || height <= 0) {
    if (fallback) {
      width = fallback->width;
      height = fallback->height;
      if (scale <= 0) {
        scale = fallback->scale;
      }
    } else {
      width = 375;
      height = 667;
      if (scale <= 0) {
        scale = 2;
      }
    }
  }
  if (scale <= 0) {
    scale = 2;
  }

  BOOL portraitDevice = NO;
  if (type.length > 0) {
    NSString *lower = type.lowercaseString;
    portraitDevice = [lower isEqualToString:@"phone"] || [lower isEqualToString:@"watch"];
  } else if (fallback) {
    portraitDevice = fallback->portrait;
  }
  // The Viewer reinterprets a flipped size for portrait devices.
  if (portraitDevice && width > height) {
    std::swap(width, height);
  }

  *outSize = CGSizeMake(width, height);
  if (outType) {
    *outType = type;
  }
  if (outKey) {
    *outKey = key;
  }
}

bool IsGestureBuiltin(Builtin builtin)
{
  return builtin == Builtin::INTERACTION || builtin == Builtin::GESTURE || builtin == Builtin::SCROLL;
}

// Tango identifies a layer by patch, not by copy. An explicit zero is
// equivalent to the whole patch only for a stable, single evaluated copy.
const char *RootLayerPathMismatch(const PatchIndexPath &path,
                                  EvalContainer *container,
                                  const std::map<PatchID, DEPatchInstance *> &rootPatches,
                                  FrameNumber frame)
{
  if (path.depth() != 1) {
    return "nested";
  }
  const PatchID target = path.lastPatchID();
  if (target == IDInvalid || !rootPatches.count(target)) {
    return "unresolved";
  }
  const LoopIndex targetIndex = path.lastLoopIndex();
  if (targetIndex == LoopIndexAny) {
    return nullptr;
  }
  if (targetIndex != 0) {
    return "loop-index";
  }
  const EvalPatchInstance *instance = container->childInstanceWithID(target);
  if (!instance || instance->loopCountNeedsToBeComputed() || instance->loopCountHasChanged(frame) ||
      instance->loopCount() != 1 || instance->evaluationLoopCount() != 1) {
    return "looped-target";
  }
  return nullptr;
}

// Reads the Layer input of a gesture patch (Interaction, Gesture, Scroll) the
// engine evaluates. An empty Interaction path observes the document. A dangling
// id, a nested target or a loop with different targets is not a root binding.
BOOL GestureLayerSource(PatchID patchID,
                        DEPatchInstance *patch,
                        EvalContainer *container,
                        const std::map<PatchID, DEPatchInstance *> &rootPatches,
                        DELayerHierarchy *rootLayers,
                        FrameNumber frame,
                        NSString **outLayer)
{
  DEPortModel *layerPort = nil;
  for (DEPortModel *input in patch.inputs) {
    if (input.tag == 100) { // LayerID port tag shared by Interaction, Gesture and Scroll.
      layerPort = input;
      break;
    }
  }
  if (!layerPort) {
    for (DEPortModel *input in patch.inputs) {
      if ([input.name isEqualToString:@"Layer"] || [input.name isEqualToString:@"Content Layer"]) {
        layerPort = input;
        break;
      }
    }
  }
  if (!layerPort) {
    return NO;
  }
  EvalPort *port = container->childEvalPort(patchID, layerPort.identifier, true);
  if (!port) {
    return NO;
  }
  const Loop &loop = port->readLoop();
  if (loop.empty()) {
    return NO;
  }
  PatchID target = IDInvalid;
  for (size_t i = 0; i < loop.size(); ++i) {
    const Value &value = loop[i];
    PatchID candidate = IDInvalid;
    if (value.type() == Type::PATCH_INDEX_PATH) {
      const PatchIndexPath path = value;
      if (!path.empty()) {
        if (RootLayerPathMismatch(path, container, rootPatches, frame)) {
          return NO;
        }
        candidate = path.lastPatchID();
      }
    } else if (value.type() == Type::UNSTRUCTURED) {
      // Static layer references are remapped to paths. Only an explicit
      // empty default can be interpreted without a resolved path.
      const auto raw = value.asUnstructuredRefOrCopy();
      if (!(raw.unstructured.type() == Unstructured::Type::ID && raw.unstructured.asId() == IDInvalid) &&
          !(raw.unstructured.type() == Unstructured::Type::INTEGER && raw.unstructured.asInteger() == 0)) {
        return NO;
      }
    } else if (value.type() != Type::INTEGER || static_cast<ID>(value) != IDInvalid) {
      return NO;
    }
    if (candidate == IDInvalid) {
      if (static_cast<Builtin>(patch.builtin) != Builtin::INTERACTION) {
        return NO;
      }
    } else if (![rootLayers find:candidate]) {
      return NO;
    }
    if (i != 0 && target != candidate) {
      return NO;
    }
    target = candidate;
  }
  if (outLayer) {
    *outLayer = target == IDInvalid ? @"document" : @(target).stringValue;
  }
  return YES;
}

bool IsAnimationBuiltin(Builtin builtin)
{
  return builtin == Builtin::BOUNCY || builtin == Builtin::CLASSIC_ANIMATION ||
    builtin == Builtin::REPEATING_MOTION || builtin == Builtin::SPRING_ANIMATION ||
    builtin == Builtin::FLUID_SPRING_ANIMATION || builtin == Builtin::DELAY;
}

bool AppendEncodedColor(NSMutableArray *values, const FloatVec4 &color)
{
  if (!std::isfinite(color.x) || !std::isfinite(color.y) ||
      !std::isfinite(color.z) || !std::isfinite(color.w)) {
    return false;
  }
  [values addObject:@{
    @"red": @(color.x),
    @"green": @(color.y),
    @"blue": @(color.z),
    @"alpha": @(color.w),
  }];
  return true;
}

bool AppendEncodedGradient(NSMutableArray *values, const GradientColor &gradient)
{
  if (gradient.type != GradientColorType::NONE || gradient.gradientStops.size() != 1) {
    return false;
  }
  return AppendEncodedColor(values, gradient.gradientStops[0].color);
}

NSArray *EncodedEvalPortValues(const EvalPort *evalPort)
{
  if (!evalPort) {
    return nil;
  }
  const ExecPort *execPort = evalPort->execPort();
  if (!execPort) {
    return nil;
  }
  const TypeInfo &typeInfo = execPort->typeInfo();
  const Type type = typeInfo.type;
  const bool supported = type == Type::FLOAT || type == Type::INTEGER || type == Type::BOOLEAN ||
    type == Type::STRING || type == Type::VEC2 || type == Type::VEC3 || type == Type::VEC4 ||
    type == Type::COLOR || type == Type::DIMENSION || type == Type::DIMENSION_VEC2;
  if (!supported) {
    return nil;
  }
  const Loop &loop = evalPort->readLoop();
  const TypeInfo *sourceTypeInfo =
    execPort->rawReadsFrom() ? &execPort->rawReadsFrom()->typeInfo() : nullptr;
  NSMutableArray *values = [NSMutableArray arrayWithCapacity:loop.size()];
  for (size_t loopIndex = 0; loopIndex < loop.size(); loopIndex++) {
    const Value &value =
      valueAtLoopIndexCasting(loop, static_cast<LoopIndex>(loopIndex), typeInfo, sourceTypeInfo);
    if (type == Type::FLOAT) {
      const Float number = static_cast<Float>(value);
      if (!std::isfinite(number)) {
        return nil;
      }
      [values addObject:@(number)];
    } else if (type == Type::INTEGER) {
      const Integer number = static_cast<Integer>(value);
      [values addObject:@(static_cast<long long>(number))];
    } else if (type == Type::BOOLEAN) {
      const Bool flag = static_cast<Bool>(value);
      [values addObject:(flag ? @YES : @NO)];
    } else if (type == Type::STRING) {
      const std::string stringValue = static_cast<std::string>(value);
      NSString *stringObject = [[NSString alloc] initWithBytes:stringValue.data()
                                                       length:stringValue.size()
                                                     encoding:NSUTF8StringEncoding];
      if (!stringObject) {
        return nil;
      }
      [values addObject:stringObject];
    } else if (type == Type::VEC2) {
      const FloatVec2 vec = static_cast<FloatVec2>(value);
      if (!std::isfinite(vec.x) || !std::isfinite(vec.y)) {
        return nil;
      }
      if (typeInfo.subtype == static_cast<Subtype>(SubtypeFloat::Size)) {
        [values addObject:@{@"width": @(vec.x), @"height": @(vec.y)}];
      } else {
        [values addObject:@{@"x": @(vec.x), @"y": @(vec.y)}];
      }
    } else if (type == Type::VEC3) {
      if (value.type() != Type::VEC3) {
        return nil;
      }
      const FloatVec3 vec = static_cast<FloatVec3>(value);
      if (!std::isfinite(vec.x) || !std::isfinite(vec.y) || !std::isfinite(vec.z)) {
        return nil;
      }
      [values addObject:@[@(vec.x), @(vec.y), @(vec.z)]];
    } else if (type == Type::VEC4) {
      const bool isColorShape =
        typeInfo.subtype != static_cast<Subtype>(SubtypeFloat::Position) &&
        typeInfo.subtype != static_cast<Subtype>(SubtypeFloat::Edges) &&
        typeInfo.subtype != static_cast<Subtype>(SubtypeFloat::CornerRadius);
      if (value.type() == Type::VEC4) {
        const FloatVec4 vec = static_cast<FloatVec4>(value);
        if (isColorShape) {
          if (!AppendEncodedColor(values, vec)) {
            return nil;
          }
        } else {
          if (!std::isfinite(vec.x) || !std::isfinite(vec.y) ||
              !std::isfinite(vec.z) || !std::isfinite(vec.w)) {
            return nil;
          }
          [values addObject:@[@(vec.x), @(vec.y), @(vec.z), @(vec.w)]];
        }
      } else if (value.type() == Type::COLOR) {
        const GradientColor gradient = static_cast<GradientColor>(value);
        if (!AppendEncodedGradient(values, gradient)) {
          return nil;
        }
      } else {
        return nil;
      }
    } else if (type == Type::COLOR) {
      if (value.type() == Type::COLOR) {
        const GradientColor gradient = static_cast<GradientColor>(value);
        if (!AppendEncodedGradient(values, gradient)) {
          return nil;
        }
      } else if (value.type() == Type::VEC4) {
        const FloatVec4 color = static_cast<FloatVec4>(value);
        if (!AppendEncodedColor(values, color)) {
          return nil;
        }
      } else {
        return nil;
      }
    } else if (type == Type::DIMENSION_VEC2) {
      if (value.type() == Type::DIMENSION_VEC2) {
        const DimensionVec2 dimensions = static_cast<DimensionVec2>(value);
        if (dimensions.x.type != DimensionType::FIXED || dimensions.y.type != DimensionType::FIXED ||
            !std::isfinite(dimensions.x.value) || !std::isfinite(dimensions.y.value)) {
          return nil;
        }
        [values addObject:@{@"width": @(dimensions.x.value), @"height": @(dimensions.y.value)}];
      } else if (value.type() == Type::VEC2) {
        const FloatVec2 size = static_cast<FloatVec2>(value);
        if (!std::isfinite(size.x) || !std::isfinite(size.y)) {
          return nil;
        }
        [values addObject:@{@"width": @(size.x), @"height": @(size.y)}];
      } else {
        return nil;
      }
    } else if (type == Type::DIMENSION) {
      if (value.type() == Type::DIMENSION) {
        const Dimension dimension = static_cast<Dimension>(value);
        if (dimension.type != DimensionType::FIXED || !std::isfinite(dimension.value)) {
          return nil;
        }
        [values addObject:@(dimension.value)];
      } else if (value.type() == Type::FLOAT || value.type() == Type::INTEGER) {
        const Float number = static_cast<Float>(value);
        if (!std::isfinite(number)) {
          return nil;
        }
        [values addObject:@(number)];
      } else {
        return nil;
      }
    }
  }
  return values;
}

// Tango's layer UUID identifies a patch, not a particular nested or looped copy.
// Layer Info reads the previous frame, so a newly collapsed loop is ambiguous too.
NSArray *EncodedLayerHandleValues(const EvalPort *evalPort,
                                  EvalContainer *container,
                                  const std::map<PatchID, DEPatchInstance *> &rootPatches,
                                  FrameNumber frame,
                                  const char **outReason)
{
  const Loop &loop = evalPort->readLoop();
  NSMutableArray *values = [NSMutableArray arrayWithCapacity:loop.size()];
  for (size_t i = 0; i < loop.size(); ++i) {
    const Value &value = loop[i];
    if (value.type() == Type::UNSTRUCTURED) {
      const auto raw = value.asUnstructuredRefOrCopy();
      if (raw.unstructured.type() != Unstructured::Type::ID) {
        *outReason = "payload";
        return nil;
      }
      if (raw.unstructured.asId() != IDInvalid) {
        *outReason = "raw-id";
        return nil;
      }
      [values addObject:@""];
      continue;
    }
    if (value.type() != Type::PATCH_INDEX_PATH) {
      *outReason = "payload";
      return nil;
    }
    const PatchIndexPath path = value;
    if (path.empty()) {
      [values addObject:@""];
      continue;
    }
    if (const char *reason = RootLayerPathMismatch(path, container, rootPatches, frame)) {
      *outReason = reason;
      return nil;
    }
    const PatchID target = path.lastPatchID();
    [values addObject:[NSString stringWithFormat:@"layer:%llu", static_cast<unsigned long long>(target)]];
  }
  return values;
}

// Patch IDs inside components are local to the component's definition. A
// nested gesture or animation output is keyed by the path of definition IDs
// from the root instance, <root>.<local>[.<local>...]:<port>, and lives only
// in ports. The evaluator's own definitions say which outputs exist; a key
// whose live port can't be read, or that names more than one evaluated copy,
// goes in unavailable under the same key.

// Components can't contain themselves, but a malformed document must not
// recurse without end.
constexpr size_t kMaxNestedComponentDepth = 64;

struct NestedBuiltinPlan {
  PatchID localID;
  Builtin builtin;
  bool gesture;
  std::vector<PortID> outputs;
};

struct NestedContainerPlan {
  // Pins the definition so its address, the cache key, is never reused.
  std::shared_ptr<const ExecPatchContainer> main;
  std::vector<NestedBuiltinPlan> builtins;
  std::vector<PatchID> components;
};

using NestedPlanCache = std::unordered_map<const ExecPatchContainer *, NestedContainerPlan>;

struct NestedCapture {
  NestedPlanCache &plans;
  const std::map<PatchID, DEPatchInstance *> &rootPatches;
  EvalContainer *rootContainer;
  FrameNumber frame;
  size_t frameIndex;
  NSMutableDictionary *ports;
  NSMutableSet<NSString *> *unavailable;
  NSMutableSet<NSString *> *reportedLayerHandles;
};

// Definitions only change with the document, so each is planned once.
const NestedContainerPlan &PlanForDefinition(const std::shared_ptr<const ExecPatchContainer> &main,
                                             NestedPlanCache &plans)
{
  auto it = plans.find(main.get());
  if (it != plans.end()) {
    return it->second;
  }
  NestedContainerPlan plan;
  plan.main = main;
  for (const auto &subpatch : main->subpatches()) {
    if (const ExecBuiltinInstance *builtin = subpatch->asBuiltinInstance()) {
      const Builtin kind = builtin->builtin();
      const bool gesture = IsGestureBuiltin(kind);
      if (!gesture && !IsAnimationBuiltin(kind)) {
        continue;
      }
      NestedBuiltinPlan entry{subpatch->identifier(), kind, gesture, {}};
      for (const ExecPort &output : subpatch->instanceExecPatch()->outputs()) {
        entry.outputs.push_back(output.identifier());
      }
      plan.builtins.push_back(std::move(entry));
    } else if (subpatch->asComponentInstance()) {
      plan.components.push_back(subpatch->identifier());
    }
  }
  return plans.emplace(main.get(), std::move(plan)).first->second;
}

NSString *NestedPath(NSString *parent, PatchID localID)
{
  return [NSString stringWithFormat:@"%@.%llu", parent, static_cast<unsigned long long>(localID)];
}

// The subtree's outputs can't be named, so only the categories can say so.
void MarkNestedCategories(NSMutableSet<NSString *> *unavailable)
{
  [unavailable addObject:@"gestures"];
  [unavailable addObject:@"animations"];
}

// container is the single evaluated copy that holds the builtin, or nullptr
// when there isn't exactly one; then every output is unavailable.
void CaptureNestedBuiltin(NestedCapture &capture,
                          EvalContainer *container,
                          const NestedBuiltinPlan &plan,
                          NSString *path)
{
  NSString *builtinPath = NestedPath(path, plan.localID);
  EvalBuiltinInstance *live = container ? container->builtinInstanceWithID(plan.localID) : nullptr;
  if (live && live->builtin() != plan.builtin) {
    live = nullptr;
  }
  for (const PortID portID : plan.outputs) {
    NSString *key = [NSString stringWithFormat:@"%@:%llu", builtinPath, static_cast<unsigned long long>(portID)];
    // An output the patch never wrote reads its default, which isn't an observation.
    const EvalPort *evalPort = live ? live->portWithIdentifer(portID, false) : nullptr;
    NSArray *values = nil;
    if (evalPort && evalPort->execPort() && !evalPort->usingDefaultValue()) {
      if (evalPort->execPort()->isLayerValuePort()) {
        // Handles are absolute paths, resolved against the root like root handles.
        const char *reason = nullptr;
        values = EncodedLayerHandleValues(
          evalPort, capture.rootContainer, capture.rootPatches, capture.frame, &reason);
        if (!values) {
          NSString *report = [NSString stringWithFormat:@"%@ reason=%s", key, reason];
          if (![capture.reportedLayerHandles containsObject:report]) {
            [capture.reportedLayerHandles addObject:report];
            fprintf(stderr, "LayerHandle port=%s frame=%zu reason=%s\n", key.UTF8String, capture.frameIndex, reason);
          }
        }
      } else {
        values = EncodedEvalPortValues(evalPort);
      }
    }
    if (values) {
      capture.ports[key] = values;
    } else {
      [capture.unavailable addObject:key];
    }
  }
  // Nested outputs don't identify the Layer input. Equal values can't prove equal targets.
  if (plan.gesture || plan.outputs.empty()) {
    [capture.unavailable addObject:plan.gesture ? @"gestures" : @"animations"];
  }
}

// Loop copies share one definition, so any copy that was evaluated shows the
// nested structure; none of them is a value.
EvalContainerInstance *StructuralCopy(const EvalContainerInstance *instance, PatchID localID)
{
  EvalContainerInstance *found = nullptr;
  const LoopCount count = instance->existingEvalContainerCount();
  for (LoopIndex i = 0; i < count; ++i) {
    EvalContainerInstance *copy = instance->evalContainer(i)->patchContainerInstanceWithID(localID);
    if (copy && copy->existingEvalContainerCount()) {
      return copy;
    }
    if (!found) {
      found = copy;
    }
  }
  return found;
}

// parent is the container holding instance. When observable is false an
// ancestor has no single evaluated copy, and instance only shows structure.
void CaptureNestedInstance(NestedCapture &capture,
                           EvalContainerInstance *instance,
                           EvalContainer *parent,
                           PatchID localID,
                           NSString *path,
                           size_t depth,
                           bool observable)
{
  const auto &main = instance->main();
  if (depth > kMaxNestedComponentDepth || !main) {
    MarkNestedCategories(capture.unavailable);
    return;
  }
  const LoopCount count = instance->existingEvalContainerCount();
  const bool consistent = count == instance->evaluationLoopCount();
  EvalContainer *container = count ? instance->evalContainer(0) : nullptr;
  const bool observed = observable && consistent && count == 1 && instance->identifier() == localID &&
    container->patchIndexPath() == parent->patchIndexPath().child(localID, 0);
  const NestedContainerPlan &plan = PlanForDefinition(main, capture.plans);
  for (const NestedBuiltinPlan &builtin : plan.builtins) {
    CaptureNestedBuiltin(capture, observed ? container : nullptr, builtin, path);
  }
  for (const PatchID childID : plan.components) {
    EvalContainerInstance *child = observed ? container->patchContainerInstanceWithID(childID)
                                            : StructuralCopy(instance, childID);
    if (!child) {
      // Unresolved component: what it holds is unknown.
      MarkNestedCategories(capture.unavailable);
      continue;
    }
    CaptureNestedInstance(capture, child, container, childID, NestedPath(path, childID), depth + 1, observed);
  }
}

// Root builtins are captured from the document model; this covers the
// component instances under the root.
void CaptureNestedState(NestedCapture &capture, EvalContainerInstance *root)
{
  const NestedContainerPlan &plan = PlanForDefinition(root->main(), capture.plans);
  for (const PatchID rootInstanceID : plan.components) {
    EvalContainerInstance *instance = capture.rootContainer->patchContainerInstanceWithID(rootInstanceID);
    if (!instance || !capture.rootPatches.count(rootInstanceID)) {
      MarkNestedCategories(capture.unavailable);
      continue;
    }
    NSString *path = [NSString stringWithFormat:@"%llu", static_cast<unsigned long long>(rootInstanceID)];
    CaptureNestedInstance(capture, instance, capture.rootContainer, rootInstanceID, path, 1, true);
  }
}

bool IsRendererMediaResource(DEResourceType type)
{
  switch (type) {
    case DEResourceTypeImage:
    case DEResourceTypeVideo:
    case DEResourceTypeSound:
    case DEResourceTypeKeyframes:
    case DEResourceTypeLottieAnimation:
    case DEResourceTypeModel3D:
      return true;
    default:
      return false;
  }
}

void CollectResourceInfos(DIdentifierDictionary<DEResourceInfo *> *resources,
                          NSMutableDictionary<NSNumber *, DEResourceInfo *> *out)
{
  if (!resources) {
    return;
  }
  [resources enumerateObjects:^(DEIdentifier identifier, DEResourceInfo *resource, BOOL *stop) {
    if (!resource) {
      return;
    }
    DEIdentifier opaque = resource.opaque;
    if (opaque == 0) {
      opaque = identifier;
    }
    if (opaque != 0) {
      out[@(opaque)] = resource;
    }
  }];
}

bool ResourceIsLoaded(id<DRMediaManager> mediaManager, DEResourceInfo *resource, CGSize size, CGFloat scale)
{
  const diamond::engine::ID opaque = resource.opaque;
  switch (resource.type) {
    case DEResourceTypeImage: {
      auto response = [mediaManager imageWithId:opaque forSize:size withScale:scale];
      return response->status() == diamond::media::ImageRequestStatus::Ready;
    }
    case DEResourceTypeVideo:
      return [mediaManager videoURLWithId:opaque] != nil;
    case DEResourceTypeSound:
      return [mediaManager soundURLWithId:opaque] != nil;
    case DEResourceTypeKeyframes:
      return [mediaManager keyframesURLWithId:opaque] != nil;
    case DEResourceTypeLottieAnimation:
      return [mediaManager lottieAnimationURLWithId:opaque] != nil;
    case DEResourceTypeModel3D:
      return [mediaManager model3DURLWithId:opaque] != nil;
    default:
      return true;
  }
}

// The renderer only learns which media a frame needs after that frame has been
// stepped, and requests it at the frame boundary. Ask for the document's local
// media before the first scheduled frame so the opening frame is not rendered
// with missing images/videos.
void PreloadLocalResources(DRRenderer *renderer,
                           DRRendererEngineBridge *rendererBridge,
                           NSDictionary<NSNumber *, DEResourceInfo *> *resources)
{
  id<DRMediaManager> mediaManager = renderer.mediaManager;
  NSMutableArray<DEResourceInfo *> *requested = [NSMutableArray array];
  NSFileManager *fileManager = [NSFileManager defaultManager];
  for (NSNumber *key in resources) {
    DEResourceInfo *resource = resources[key];
    if (!IsRendererMediaResource(resource.type)) {
      continue;
    }
    NSURL *fileURL = resource.urlsForType[@(DEResourceInfoURLTypeFile)];
    if (!fileURL.isFileURL || ![fileManager fileExistsAtPath:fileURL.path]) {
      continue;
    }
    if (![mediaManager needsToRequestResource:resource.opaque]) {
      continue;
    }
    [mediaManager requireResource:resource.opaque];
    [requested addObject:resource];
  }
  if (requested.count == 0) {
    return;
  }
  [rendererBridge requestDesiredResourceForMediaManager:mediaManager];

  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
  while (requested.count > 0) @autoreleasepool {
    for (NSInteger i = requested.count - 1; i >= 0; --i) {
      if (ResourceIsLoaded(mediaManager, requested[i], renderer.screenSize, renderer.screenScale)) {
        [requested removeObjectAtIndex:i];
      }
    }
    if (requested.count == 0) {
      break;
    }
    if ([deadline timeIntervalSinceNow] <= 0) {
      for (DEResourceInfo *resource in requested) {
        fprintf(stderr,
                "OrigamiCapture: warning: local resource %llu (type %zu) was not ready before the first frame\n",
                static_cast<unsigned long long>(resource.opaque),
                static_cast<size_t>(resource.type));
      }
      break;
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, true);
  }
  [mediaManager resetDesiredResources];
}

void CollectUnreadyVideoPlayers(CALayer *layer,
                                NSSet<NSString *> *timedOutURLs,
                                NSMutableArray<DRAVPlayerLayer *> *pending)
{
  if (!layer) {
    return;
  }
  if ([layer isKindOfClass:[DRAVPlayerLayer class]]) {
    DRAVPlayerLayer *playerLayer = (DRAVPlayerLayer *)layer;
    NSURL *url = playerLayer.videoURL;
    if (url.isFileURL && !playerLayer.isReadyToPlay && ![timedOutURLs containsObject:url.absoluteString]) {
      [pending addObject:playerLayer];
    }
  }
  for (CALayer *sublayer in layer.sublayers) {
    CollectUnreadyVideoPlayers(sublayer, timedOutURLs, pending);
  }
}

// A video layer creates its AVPlayerItem asynchronously when the layer is
// configured. Its snapshot is empty until that item is ready, so wait for the
// local file to load before capturing the frame.
void WaitForVideoPlayersReady(DRRenderer *renderer,
                              NSMutableSet<NSString *> *timedOutURLs,
                              NSTimeInterval timeout)
{
  CALayer *rootLayer = renderer.outputView.layer;
  if (!rootLayer) {
    return;
  }
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
  while (true) @autoreleasepool {
    NSMutableArray<DRAVPlayerLayer *> *pending = [NSMutableArray array];
    CollectUnreadyVideoPlayers(rootLayer, timedOutURLs, pending);
    if (pending.count == 0) {
      return;
    }
    if ([deadline timeIntervalSinceNow] <= 0) {
      for (DRAVPlayerLayer *playerLayer in pending) {
        NSString *urlString = playerLayer.videoURL.absoluteString;
        if (urlString.length > 0) {
          [timedOutURLs addObject:urlString];
          fprintf(stderr, "OrigamiCapture: warning: video did not become ready: %s\n", urlString.UTF8String);
        }
      }
      return;
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, true);
  }
}

// Stepping leaves the renderer stopped, so DRAVPlayerLayer skips timing updates.
// Its snapshot reads the AVPlayer's clock, not the evaluated VideoSettings.
using PendingVideos = std::map<PatchIndexPath, NSURL *>;
BOOL SeekSynchronousVideos(CALayer *layer, const RenderState &state, PendingVideos &pending,
                           size_t frameIndex, CFTimeInterval deadline)
{
  if ([layer isKindOfClass:[DRAVPlayerLayer class]]) {
    DRAVPlayerLayer *source = (DRAVPlayerLayer *)layer;
    const auto path = source.associatedLayerPath;
    auto requested = pending.find(path);
    if (requested == pending.end()) {
      return YES;
    }
    if (![source.videoURL isEqual:requested->second]) {
      return NO;
    }
    AVPlayer *player = source.player;
    const double seconds = state.getLayerMustCheckIfValid(path).video->currentTime;
    if (!std::isfinite(seconds) || seconds < 0 || player.rate != 0) {
      return NO;
    }
    // A URL change can leave the previous item ready.
    AVPlayerItem *item = nil;
    while (CACurrentMediaTime() < deadline) {
      item = player.currentItem;
      AVAsset *asset = item.asset;
      if (source.isReadyToPlay && item.status == AVPlayerItemStatusReadyToPlay &&
          [asset isKindOfClass:[AVURLAsset class]] && [((AVURLAsset *)asset).URL isEqual:source.videoURL]) {
        break;
      }
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, true);
    }
    if (CACurrentMediaTime() >= deadline || player.rate != 0) {
      return NO;
    }

    // Match DRAVPlayerLayer's seek timescale, but allow no keyframe slop.
    const CMTime target = CMTimeMakeWithSeconds(seconds, 600);
    if (!CMTIME_IS_NUMERIC(target)) {
      return NO;
    }
    __block BOOL done = NO;
    __block BOOL finished = NO;
    [player seekToTime:target toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero
        completionHandler:^(BOOL completed) {
          dispatch_async(dispatch_get_main_queue(), ^{
            finished = completed;
            done = YES;
          });
        }];
    while (!done && CACurrentMediaTime() < deadline) {
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, true);
    }
    if (!done) {
      [item cancelPendingSeeks];
    }
    // CMTimeMakeWithSeconds can truncate by more than half a tick. Check the exact seek target.
    const CMTime actual = player.currentTime;
    const BOOL accurate = finished && source.isReadyToPlay && player.currentItem == item &&
      item.status == AVPlayerItemStatusReadyToPlay && player.rate == 0 && CMTIME_IS_NUMERIC(actual) &&
      CMTimeCompare(actual, target) == 0;
    fprintf(stderr, "OrigamiCapture: frame %zu synchronous video seek patch=%llu loop=%llu requested=%.9f "
                    "target=%.9f actual=%.9f finished=%d accurate=%d\n",
            frameIndex, static_cast<unsigned long long>(path.lastPatchID()),
            static_cast<unsigned long long>(path.lastLoopIndex()), seconds, CMTimeGetSeconds(target),
            CMTimeGetSeconds(actual), finished, accurate);
    pending.erase(requested);
    return accurate;
  }
  if (layer.mask && !SeekSynchronousVideos(layer.mask, state, pending, frameIndex, deadline)) {
    return NO;
  }
  for (CALayer *sublayer in layer.sublayers) {
    if (!SeekSynchronousVideos(sublayer, state, pending, frameIndex, deadline)) {
      return NO;
    }
  }
  return YES;
}

} // namespace

@interface CaptureTouchState : NSObject
@property (nonatomic, strong, nullable) NSArray<DEPatchIndexPathModel *> *hits;
@property (nonatomic, assign) CGPoint point;
@property (nonatomic, strong, nullable) DRAbstractTouch *touch;
@end

@implementation CaptureTouchState
@end

@interface CaptureTextInputDelegate : NSObject <DRRendererTextInputDelegate>
- (instancetype)initWithEvaluator:(DREvaluator *)evaluator;
- (BOOL)insertText:(NSString *)text
           renderer:(DRRenderer *)renderer
       errorMessage:(NSString **)errorMessage;
- (BOOL)pressEnterWithRenderer:(DRRenderer *)renderer
                  errorMessage:(NSString **)errorMessage;
@end

@implementation CaptureTextInputDelegate {
  DREvaluator *_evaluator;
  diamond::engine::PatchIndexPath _editingLayerPath;
  NSString *_editingText;
}

- (instancetype)initWithEvaluator:(DREvaluator *)evaluator
{
  self = [super init];
  if (self) {
    _evaluator = evaluator;
  }
  return self;
}

- (BOOL)hasFocusedTextField
{
  return !_editingLayerPath.empty();
}

- (void)renderer:(DRRenderer *)renderer
  beganTextEditingWithText:(NSString *)initialText
                 multiLine:(BOOL)multiLine
              keyboardType:(const diamond::engine::KeyboardType)keyboardType
                     theme:(const diamond::engine::KeyboardTheme)theme
         spellcheckEnabled:(BOOL)spellcheckEnabled
              forLayerPath:(const diamond::engine::PatchIndexPath &)layerPath
{
  (void)renderer;
  (void)multiLine;
  (void)keyboardType;
  (void)theme;
  (void)spellcheckEnabled;

  NSString *text = initialText ?: @"";
  _editingLayerPath = layerPath;
  _editingText = [text copy];

  const auto textFieldLayerPath = layerPath;
  [_evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
    [input setInitialText:text forTextField:textFieldLayerPath];
  }];
}

- (void)renderer:(DRRenderer *)renderer
  updateEditingText:(NSString *)editingText
       forLayerPath:(const diamond::engine::PatchIndexPath &)layerPath
{
  if (_editingLayerPath != layerPath) {
    return;
  }

  __block int64_t textFieldLastChanged = 0;
  [_evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
    textFieldLastChanged = input.textFieldLastChanged;
  }];
  if (renderer.frameNumber > textFieldLastChanged) {
    NSString *text = editingText ?: @"";
    if (![_editingText isEqualToString:text]) {
      _editingText = [text copy];
    }
  }
}

- (void)renderer:(DRRenderer *)renderer endedTextEditingForLayerPath:(const diamond::engine::PatchIndexPath &)layerPath
{
  (void)renderer;
  (void)layerPath;
  _editingLayerPath = diamond::engine::emptyPatchIndexPath();
  _editingText = nil;
}

- (void)renderer:(DRRenderer *)renderer
  switchTextEditingInputFromLayer:(const diamond::engine::PatchIndexPath &)fromLayer
                          toLayer:(const diamond::engine::PatchIndexPath &)toLayer
                     startingText:(NSString *)initialText
                        multiLine:(BOOL)multiLine
                     keyboardType:(const diamond::engine::KeyboardType)keyboardType
                            theme:(const diamond::engine::KeyboardTheme)theme
                spellcheckEnabled:(BOOL)spellcheckEnabled
{
  [self renderer:renderer endedTextEditingForLayerPath:fromLayer];
  [self renderer:renderer
    beganTextEditingWithText:initialText
                   multiLine:multiLine
                keyboardType:keyboardType
                       theme:theme
           spellcheckEnabled:spellcheckEnabled
                forLayerPath:toLayer];
}

- (BOOL)insertText:(NSString *)text
           renderer:(DRRenderer *)renderer
       errorMessage:(NSString **)errorMessage
{
  if (![self hasFocusedTextField]) {
    if (errorMessage) {
      *errorMessage = @"text event with no focused text field";
    }
    return NO;
  }
  NSString *updated = [_editingText stringByAppendingString:text];
  _editingText = [updated copy];

  const auto layerPath = _editingLayerPath;
  const int64_t nextFrameNumber = renderer.nextFrameNumber;
  [_evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
    [input sendUpdateText:updated forTextField:layerPath nextFrameNumber:nextFrameNumber];
  }];
  return YES;
}

- (BOOL)pressEnterWithRenderer:(DRRenderer *)renderer
                  errorMessage:(NSString **)errorMessage
{
  if (![self hasFocusedTextField]) {
    if (errorMessage) {
      *errorMessage = @"submit event with no focused text field";
    }
    return NO;
  }
  const auto layerPath = _editingLayerPath;
  const int64_t nextFrameNumber = renderer.nextFrameNumber;
  [_evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
    [input setTextFieldEnterPressed:layerPath nextFrameNumber:nextFrameNumber];
  }];
  return YES;
}

@end

static BOOL ValidateSchedule(
    NSArray *schedule,
    NSString **errorMessage)
{
  if (![schedule isKindOfClass:[NSArray class]]) {
    *errorMessage = @"schedule must be a JSON array";
    return NO;
  }
  if (schedule.count == 0) {
    *errorMessage = @"schedule must contain at least one frame";
    return NO;
  }

  NSMutableSet<NSNumber *> *activeTouches = [NSMutableSet set];
  NSMutableSet<NSString *> *keysDown = [NSMutableSet set];
  BOOL hoverActive = NO;

  for (NSUInteger frameIndex = 0; frameIndex < schedule.count; frameIndex++) {
    id frameObject = schedule[frameIndex];
    if (![frameObject isKindOfClass:[NSDictionary class]]) {
      *errorMessage = [NSString stringWithFormat:@"frame %zu is not an object", frameIndex];
      return NO;
    }
    NSDictionary *frame = frameObject;
    double dt = 0;
    if (!ReadFiniteNumber(frame[@"dt"], &dt) || dt <= 0 || dt * 1e9 > 9.0e18) {
      *errorMessage = [NSString stringWithFormat:@"frame %zu has invalid dt", frameIndex];
      return NO;
    }
    id eventsObject = frame[@"events"];
    if (![eventsObject isKindOfClass:[NSArray class]]) {
      *errorMessage = [NSString stringWithFormat:@"frame %zu has no events array", frameIndex];
      return NO;
    }
    NSArray *events = eventsObject;
    if (frameIndex == 0 && events.count > 0) {
      *errorMessage = @"first frame must be empty";
      return NO;
    }
    for (NSUInteger eventIndex = 0; eventIndex < events.count; eventIndex++) {
      id eventObject = events[eventIndex];
      if (![eventObject isKindOfClass:[NSDictionary class]]) {
        *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu is not an object", frameIndex, eventIndex];
        return NO;
      }
      NSDictionary *event = eventObject;
      id kindObject = event[@"kind"];
      if (![kindObject isKindOfClass:[NSString class]]) {
        *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has no kind", frameIndex, eventIndex];
        return NO;
      }
      NSString *kind = kindObject;
      if ([kind isEqualToString:@"down"] || [kind isEqualToString:@"move"] || [kind isEqualToString:@"up"]) {
        uint64_t touchID = 0;
        double x = 0, y = 0;
        if (!ReadPositiveInteger(event[@"id"], &touchID) || !ReadFiniteNumber(event[@"x"], &x) ||
            !ReadFiniteNumber(event[@"y"], &y)) {
          *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has invalid touch", frameIndex, eventIndex];
          return NO;
        }
        NSNumber *key = @(touchID);
        if ([kind isEqualToString:@"down"]) {
          if ([activeTouches containsObject:key]) {
            *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu repeats touch down", frameIndex, eventIndex];
            return NO;
          }
          [activeTouches addObject:key];
        } else if ([kind isEqualToString:@"move"]) {
          if (![activeTouches containsObject:key]) {
            *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu moves an inactive touch", frameIndex, eventIndex];
            return NO;
          }
        } else {
          if (![activeTouches containsObject:key]) {
            *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu lifts an inactive touch", frameIndex, eventIndex];
            return NO;
          }
          [activeTouches removeObject:key];
        }
      } else if ([kind isEqualToString:@"keyDown"] || [kind isEqualToString:@"keyUp"]) {
        id keyObject = event[@"key"];
        if (![keyObject isKindOfClass:[NSString class]] || [(NSString *)keyObject length] == 0) {
          *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has invalid key", frameIndex, eventIndex];
          return NO;
        }
        NSString *key = keyObject;
        if ([kind isEqualToString:@"keyDown"]) {
          if ([keysDown containsObject:key]) {
            *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu repeats key down", frameIndex, eventIndex];
            return NO;
          }
          [keysDown addObject:key];
        } else {
          if (![keysDown containsObject:key]) {
            *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu lifts an inactive key", frameIndex, eventIndex];
            return NO;
          }
          [keysDown removeObject:key];
        }
      } else if ([kind isEqualToString:@"hover"]) {
        double x = 0, y = 0;
        if (!ReadFiniteNumber(event[@"x"], &x) || !ReadFiniteNumber(event[@"y"], &y)) {
          *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has invalid hover", frameIndex, eventIndex];
          return NO;
        }
        hoverActive = YES;
      } else if ([kind isEqualToString:@"hoverEnd"]) {
        hoverActive = NO;
      } else if ([kind isEqualToString:@"microphone"]) {
        auto normalized = [](id object) {
          double value = 0;
          return ReadFiniteNumber(object, &value) && value >= 0 && value <= 1;
        };
        NSArray *bins = event[@"spectrum"];
        if (event.count != 4 || !normalized(event[@"level"]) || !normalized(event[@"peak"]) ||
            ![bins isKindOfClass:[NSArray class]] || bins.count == 0 || bins.count > 32) {
          *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has invalid microphone data", frameIndex, eventIndex];
          return NO;
        }
        for (id bin in bins) {
          if (!normalized(bin)) {
            *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has invalid spectrum bin", frameIndex, eventIndex];
            return NO;
          }
        }
      } else if ([kind isEqualToString:@"location"]) {
        double latitude = 0;
        double longitude = 0;
        if (event.count != 3 || !ReadFiniteNumber(event[@"latitude"], &latitude) ||
            !ReadFiniteNumber(event[@"longitude"], &longitude)) {
          *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has invalid location", frameIndex, eventIndex];
          return NO;
        }
        if (latitude < -90.0 || latitude > 90.0 || longitude < -180.0 || longitude > 180.0) {
          *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu location is out of range", frameIndex, eventIndex];
          return NO;
        }
      } else if ([kind isEqualToString:@"text"]) {
        id textObject = event[@"text"];
        if (event.count != 2 || ![textObject isKindOfClass:[NSString class]] ||
            [(NSString *)textObject length] == 0) {
          *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has invalid text", frameIndex, eventIndex];
          return NO;
        }
      } else if ([kind isEqualToString:@"submit"]) {
        if (event.count != 1) {
          *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has invalid submit", frameIndex, eventIndex];
          return NO;
        }
      } else {
        *errorMessage = [NSString stringWithFormat:@"frame %zu event %zu has unhandled kind %@", frameIndex, eventIndex, kind];
        return NO;
      }
    }
  }
  return YES;
}

int main(int argc, const char *argv[])
{
  @autoreleasepool {
    const bool composited = argc > 4 && strcmp(argv[argc - 1], "--composited") == 0;
    const int args = argc - (composited ? 1 : 0);
    const bool srgb = args == 5 && strcmp(argv[4], "--srgb") == 0;
    if (args != 4 && !srgb) {
      fprintf(stderr, "usage: OrigamiCapture input.origami schedule.json NEW_OUTPUT_DIR [--srgb] [--composited]\n");
      return 2;
    }
    if (srgb) {
      [[DRMainColorSpace deviceColorSpace] useGenericColorSpace];
    }
    NSString *inputPath = [NSString stringWithUTF8String:argv[1]];
    NSString *schedulePath = [NSString stringWithUTF8String:argv[2]];
    NSString *outputDirPath = [NSString stringWithUTF8String:argv[3]];
    NSFileManager *fileManager = [NSFileManager defaultManager];
    if (![fileManager fileExistsAtPath:inputPath]) {
      return Fail([NSString stringWithFormat:@"input not found: %@", inputPath]);
    }
    NSError *error = nil;
    NSData *scheduleData = [NSData dataWithContentsOfFile:schedulePath options:0 error:&error];
    if (!scheduleData) {
      return Fail([NSString stringWithFormat:@"could not read schedule: %@", error.localizedDescription]);
    }
    id scheduleObject = [NSJSONSerialization JSONObjectWithData:scheduleData options:0 error:&error];
    if (!scheduleObject || ![scheduleObject isKindOfClass:[NSArray class]]) {
      return Fail([NSString stringWithFormat:@"invalid schedule JSON: %@", error.localizedDescription ?: @"expected array"]);
    }
    NSArray *schedule = scheduleObject;
    NSString *validationError = nil;
    if (!ValidateSchedule(schedule, &validationError)) {
      return Fail(validationError);
    }
    if ([fileManager fileExistsAtPath:outputDirPath]) {
      return Fail(@"output directory must not already exist");
    }
    if (![fileManager createDirectoryAtPath:outputDirPath
                withIntermediateDirectories:YES
                                 attributes:nil
                                      error:&error]) {
      return Fail([NSString stringWithFormat:@"could not create output directory: %@", error.localizedDescription]);
    }

    // Foundation may ignore TMPDIR under sandbox-exec. Keep all writes in the fresh capture directory.
    NSURL *outputURL = [NSURL fileURLWithPath:outputDirPath isDirectory:YES];
    NSURL *bundleURL = [outputURL URLByAppendingPathComponent:@"source.diamond" isDirectory:YES];
    NSURL *cacheDirectoryURL = [outputURL URLByAppendingPathComponent:@"resources" isDirectory:YES];
    DDocument *archive = [[DDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:inputPath]
                                                        fileType:DOrigamiDocumentType
                                                           error:&error];
    if (![archive writeDiamondBundleToURL:bundleURL error:&error]) {
      return Fail([NSString stringWithFormat:@"could not open document: %@", error.localizedDescription]);
    }

    if (![fileManager createDirectoryAtURL:cacheDirectoryURL withIntermediateDirectories:NO attributes:nil error:&error]) {
      return Fail([NSString stringWithFormat:@"could not create cache directory: %@", error.localizedDescription]);
    }

    [DDocument copyEmbeddedFontsFromBundleURL:bundleURL toCacheDirectory:cacheDirectoryURL error:nil];
    NSURL *fontsDirectoryURL = [cacheDirectoryURL URLByAppendingPathComponent:DDocumentFontsPath isDirectory:YES];
    DFontManager *fontManager = [[DFontManager alloc] initWithFontsDirectoryURL:fontsDirectoryURL];
    [fontManager registerEmbeddedFonts];

    NSFileWrapper *fileWrapper = [[NSFileWrapper alloc] initWithURL:bundleURL
                                                          options:NSFileWrapperReadingImmediate
                                                            error:&error];
    if (!fileWrapper) {
      return Fail([NSString stringWithFormat:@"could not read document bundle: %@", error.localizedDescription]);
    }
    NSDictionary *serialized = [fileWrapper recursiveTransformToSerializedWithBaseURL:bundleURL];

    diamond::client::IDeviceClientFactory::is_test = true;
    diamond::client::apple::DeviceClientFactoryImpl::registerFactory();

    DEEngineBridge *engineBridge = [DEEngineBridge newForExecution];
    if (!engineBridge) {
      return Fail(@"could not create engine bridge");
    }

    const auto &rendererBridge = [engineBridge rendererBridgeForEvaluator:diamond::DefaultEvaluatorID];
    if (!rendererBridge) {
      return Fail(@"could not get renderer bridge");
    }
    diamond::RendererServerChannel::Ptr localEngineChannel = std::make_shared<diamond::RendererServerChannel>();
    auto engineCallbackQueue = diamond::dispatch::QueueApple::create(
      "com.origami.capture.engine.callback", diamond::dispatch::IQueue::Type::Serial, {.marked = true});
    diamond::RendererClientChannel::Ptr localRendererClientChannel =
      std::make_shared<diamond::RendererClientChannel>(engineCallbackQueue);
    localEngineChannel->connect(localRendererClientChannel);
    localRendererClientChannel->connect(localEngineChannel);
    rendererBridge->addChannel(localEngineChannel);

    DRRendererEngineBridge *rendererEngineBridge =
      [[DRRendererEngineBridge alloc] initWithChannel:localRendererClientChannel
                                          engineQueue:[engineBridge engineQueue]
                                  engineCallbackQueue:engineCallbackQueue];
    if (!rendererEngineBridge) {
      return Fail(@"could not create renderer engine bridge");
    }

    auto deviceClient = diamond::client::IDeviceClientFactory::createDeviceClient(
      diamond::client::DeviceClientType::Preview, nullptr);
    if (!deviceClient) {
      return Fail(@"could not create device client");
    }
    DREvaluator *evaluator = [[DREvaluator alloc] initWithRendererBridge:rendererEngineBridge deviceClient:deviceClient];
    if (!evaluator) {
      return Fail(@"could not create evaluator");
    }
    evaluator.selfishlyUtilizeEngineForFPS = YES;
    evaluator.isForPreview = NO;

    __block DRRenderer *createdRenderer = nil;
    [DRRendererFactory createRendererOfClass:[DRRendererFactory preferredRendererClass]
                               withEvaluator:evaluator
                                  completion:^(DRRenderer *_Nullable renderer) {
                                    createdRenderer = renderer;
                                  }];
    DRRenderer *renderer = createdRenderer;
    if (!renderer) {
      return Fail(@"could not create renderer");
    }
    renderer.shouldHandleMediaPlaybackAndCapture = NO;
    renderer.isPreview = NO;
    renderer.forceScreenSizeOnRootLayer = YES;
    renderer.screenSize = CGSizeMake(375, 667);
    renderer.screenScale = 1.0;
    renderer.mediaManager.cacheDirectoryURL = cacheDirectoryURL;
    renderer.mediaManager.screenSize = renderer.screenSize;
    renderer.mediaManager.screenScale = 1.0;
    CaptureTextInputDelegate *textInputDelegate = [[CaptureTextInputDelegate alloc] initWithEvaluator:evaluator];
    renderer.textInputDelegate = textInputDelegate;

    // Initial engine configuration before loading, like DRPreview.
    [engineBridge beginTransaction];
    [engineBridge setResourceCachePath:cacheDirectoryURL completion:NULL];
    [engineBridge setFrameRate:60 completion:NULL];
    DEDeviceInfo *initialDevice = [DEDeviceInfo genericDeviceWithName:@"OrigamiCapture"
                                                               scale:1.0
                                                          screenSize:CGSizeMake(375, 667)
                                                    deviceIdentifier:nil];
    [engineBridge setDeviceInfo:initialDevice completion:NULL];
    if (!CommitAndWait(engineBridge, 60.0)) {
      return Fail(@"timed out configuring engine");
    }

    __block DEComposition *composition = nil;
    __block NSDictionary<id, id> *oldEditorData = nil;
    __block DIdentifierDictionary<DEResourceInfo *> *loadedRootResources = nil;
    __block NSDictionary<NSString *, DEComponentAndValues *> *loadedComponents = nil;
    __block NSError *loadError = nil;
    __block BOOL loadDone = NO;
    dispatch_semaphore_t loadSemaphore = dispatch_semaphore_create(0);
    [engineBridge loadFromSerializedRepresentation:serialized
                                     documentType:nil
                                      resetOnLoad:YES
                     additionalForcedUpgradeBlock:nil
                                   withCompletion:^(DEFileMetadata *fileMetadata,
                                                    DEComposition *loadedComposition,
                                                    DEDeviceInfo *device,
                                                    DIdentifierDictionary<DEValue *> *rootValues,
                                                    DIdentifierDictionary<DEResourceInfo *> *rootResources,
                                                    NSDictionary<NSString *, DEComponentAndValues *> *components,
                                                    NSDictionary<NSString *, DEStyledSystemInfo *> *systemStyles,
                                                    NSDictionary<id, id> *_Nullable editorData,
                                                    NSArray<NSError *> *_Nullable warnings,
                                                    NSError *_Nullable loadFailure) {
                                     (void)fileMetadata;
                                     (void)device;
                                     (void)rootValues;
                                     (void)systemStyles;
                                     (void)warnings;
                                     composition = loadedComposition;
                                     oldEditorData = editorData;
                                     loadedRootResources = rootResources;
                                     loadedComponents = components;
                                     loadError = loadFailure;
                                     loadDone = YES;
                                     dispatch_semaphore_signal(loadSemaphore);
                                   }];
    if (dispatch_semaphore_wait(
          loadSemaphore, dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(120.0 * NSEC_PER_SEC))) != 0) {
      return Fail(@"timed out loading document");
    }
    if (!loadDone || loadError || !composition) {
      return Fail([NSString stringWithFormat:@"could not load document: %@",
                                             loadError.localizedDescription ?: @"unknown error"]);
    }

    CGSize screenSize = CGSizeZero;
    NSString *deviceType = nil;
    NSString *deviceKey = nil;
    ResolveScreenSize(composition, oldEditorData, &screenSize, &deviceType, &deviceKey);
    (void)deviceType;
    (void)deviceKey;
    if (!(screenSize.width > 0) || !(screenSize.height > 0)) {
      return Fail(@"document has no usable screen size");
    }

    [engineBridge beginTransaction];
    [engineBridge setFrameRate:60 completion:NULL];
    DEDeviceInfo *captureDevice = [DEDeviceInfo genericDeviceWithName:@"OrigamiCapture"
                                                               scale:1.0
                                                          screenSize:screenSize
                                                    deviceIdentifier:nil];
    [engineBridge setDeviceInfo:captureDevice completion:NULL];
    if (!CommitAndWait(engineBridge, 60.0)) {
      return Fail(@"timed out updating device info");
    }
    renderer.screenSize = screenSize;
    renderer.screenScale = 1.0;
    renderer.mediaManager.screenSize = screenSize;
    renderer.mediaManager.screenScale = 1.0;

    const auto &engineRef = [engineBridge engine];
    Engine *engine = engineRef.get();
    if (!engine) {
      return Fail(@"engine is unavailable");
    }
    ITestEvaluator *testEvaluator = engine->testEvaluator(diamond::DefaultEvaluatorID);
    if (!testEvaluator) {
      return Fail(@"default evaluator is unavailable");
    }
    auto timeProvider = std::make_shared<CaptureTimeProvider>();
    testEvaluator->test_setFrameRate(60.0);
    testEvaluator->test_setTimeProvider(timeProvider);

    NSMutableDictionary<NSNumber *, DEResourceInfo *> *localResources = [NSMutableDictionary dictionary];
    CollectResourceInfos(loadedRootResources, localResources);
    for (DEComponentAndValues *component in loadedComponents.allValues) {
      CollectResourceInfos(component.resources, localResources);
    }
    for (DEExternalComponent *external in composition.externalComponents) {
      for (DEResourceInfo *resource in external.resourcesIncludingDependencies) {
        if (resource) {
          DEIdentifier opaque = resource.opaque;
          if (opaque != 0) {
            localResources[@(opaque)] = resource;
          }
        }
      }
    }
    PreloadLocalResources(renderer, rendererEngineBridge, localResources);

    std::unordered_map<PatchID, std::string> patchNames;
    CollectModelNames(composition, patchNames);

    std::map<PatchID, DEPatchInstance *> rootPatches;
    for (DEPatchInstance *patch in composition.root.patchGraph.patches) {
      rootPatches.emplace(patch.identifier, patch);
    }

    // Each port's first rejected layer handle, per reason.
    NSMutableSet<NSString *> *reportedLayerHandles = [NSMutableSet set];
    NestedPlanCache nestedPlans;

    NSMutableArray<NSNumber *> *touchOrder = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, CaptureTouchState *> *touchStates = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *keysDown = [NSMutableArray array];
    __block BOOL hoverActive = NO;
    __block CGPoint hoverPoint = CGPointZero;

    auto setTouchesOnInput = ^{
      NSMutableArray<DRAbstractTouch *> *touches = [NSMutableArray arrayWithCapacity:touchOrder.count];
      for (NSNumber *key in touchOrder) {
        DRAbstractTouch *touch = touchStates[key].touch;
        if (touch) {
          [touches addObject:touch];
        }
      }
      [evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
        input.touches = [touches copy];
      }];
    };

    auto updateHoverOnInput = ^{
      DRRenderStateInspector *inspector = evaluator.renderStateInspector;
      if (!hoverActive || !inspector) {
        [evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
          input.mousePosition = nil;
          input.mouseHovers = @[];
        }];
        return;
      }
      CGPoint rootPoint = [inspector convertPointToRoot:hoverPoint
                                         rootIdentifier:renderer.renderRootIdentifier
                                               rootSize:renderer.screenSize];
      DRAbstractTouch *mousePosition = [DRAbstractTouch touchWithPoint:rootPoint
                                                                 force:0.0
                                                                button:MouseButton::None
                                                            identifier:1
                                                             layerPath:diamond::engine::emptyPatchIndexPath()
                                                         layerLocation:CGPointZero
                                                       ancestorTouches:nil];
      NSArray<DEPatchIndexPathModel *> *hoverLayers =
        [inspector hoveredLayerAndAncestorsForPoint:hoverPoint];
      DRAbstractTouch *hover = [DRAbstractTouch touchForHitLayers:hoverLayers
                                                      atPoint:hoverPoint
                                                    withForce:0.0
                                                       button:MouseButton::None
                                              touchIdentifier:1
                                            rendererInspector:inspector];
      [evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
        input.mousePosition = mousePosition;
        input.mouseHovers = hover ? @[ hover ] : @[];
      }];
    };

    NSMutableSet<NSString *> *timedOutVideoURLs = [NSMutableSet set];
    for (NSUInteger frameIndex = 0; frameIndex < schedule.count; frameIndex++) @autoreleasepool {
      NSDictionary *frame = schedule[frameIndex];
      NSArray *events = frame[@"events"];
      NSMutableArray<NSDictionary *> *normalizedEvents = [NSMutableArray arrayWithCapacity:events.count];

      for (NSDictionary *event in events) {
        NSString *kind = event[@"kind"];
        if ([kind isEqualToString:@"down"]) {
          uint64_t touchID = [event[@"id"] unsignedLongLongValue];
          CGPoint point = CGPointMake([event[@"x"] doubleValue], [event[@"y"] doubleValue]);
          DRRenderStateInspector *inspector = evaluator.renderStateInspector;
          if (!inspector) {
            return Fail(@"no render state available for touch hit testing");
          }
          NSArray<DEPatchIndexPathModel *> *hits =
            [inspector hitLayerAndInteractiveAncestorsForPoint:point];
          DRAbstractTouch *touch = [DRAbstractTouch touchForHitLayers:hits
                                                               atPoint:point
                                                             withForce:1.0
                                                                button:MouseButton::Left
                                                       touchIdentifier:(DRIdentifier)touchID
                                                     rendererInspector:inspector];
          if (!touch) {
            return Fail(@"could not create touch");
          }
          NSNumber *key = @(touchID);
          CaptureTouchState *state = [CaptureTouchState new];
          state.hits = hits;
          state.point = point;
          state.touch = touch;
          touchStates[key] = state;
          [touchOrder addObject:key];
          setTouchesOnInput();
          [normalizedEvents addObject:@{
            @"kind": @"down",
            @"id": @(touchID),
            @"x": @(point.x),
            @"y": @(point.y),
          }];
        } else if ([kind isEqualToString:@"move"]) {
          uint64_t touchID = [event[@"id"] unsignedLongLongValue];
          CGPoint point = CGPointMake([event[@"x"] doubleValue], [event[@"y"] doubleValue]);
          NSNumber *key = @(touchID);
          CaptureTouchState *state = touchStates[key];
          if (!state) {
            return Fail(@"move for inactive touch");
          }
          DRRenderStateInspector *inspector = evaluator.renderStateInspector;
          DRAbstractTouch *touch = [DRAbstractTouch touchForHitLayers:state.hits
                                                               atPoint:point
                                                             withForce:1.0
                                                                button:MouseButton::Left
                                                       touchIdentifier:(DRIdentifier)touchID
                                                     rendererInspector:inspector];
          if (!touch) {
            return Fail(@"could not create moved touch");
          }
          state.point = point;
          state.touch = touch;
          setTouchesOnInput();
          [normalizedEvents addObject:@{
            @"kind": @"move",
            @"id": @(touchID),
            @"x": @(point.x),
            @"y": @(point.y),
          }];
        } else if ([kind isEqualToString:@"up"]) {
          uint64_t touchID = [event[@"id"] unsignedLongLongValue];
          double x = [event[@"x"] doubleValue];
          double y = [event[@"y"] doubleValue];
          NSNumber *key = @(touchID);
          if (!touchStates[key]) {
            return Fail(@"up for inactive touch");
          }
          [touchStates removeObjectForKey:key];
          [touchOrder removeObject:key];
          setTouchesOnInput();
          [normalizedEvents addObject:@{
            @"kind": @"up",
            @"id": @(touchID),
            @"x": @(x),
            @"y": @(y),
          }];
        } else if ([kind isEqualToString:@"keyDown"] || [kind isEqualToString:@"keyUp"]) {
          NSString *key = event[@"key"];
          if ([kind isEqualToString:@"keyDown"]) {
            [keysDown addObject:key];
          } else {
            [keysDown removeObject:key];
          }
          NSArray<NSString *> *snapshot = [keysDown copy];
          [evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
            input.keysDown = snapshot;
          }];
          [normalizedEvents addObject:@{@"kind": kind, @"key": key}];
        } else if ([kind isEqualToString:@"hover"]) {
          hoverActive = YES;
          hoverPoint = CGPointMake([event[@"x"] doubleValue], [event[@"y"] doubleValue]);
          updateHoverOnInput();
          [normalizedEvents addObject:@{
            @"kind": @"hover",
            @"x": @(hoverPoint.x),
            @"y": @(hoverPoint.y),
          }];
        } else if ([kind isEqualToString:@"hoverEnd"]) {
          hoverActive = NO;
          updateHoverOnInput();
          [normalizedEvents addObject:@{@"kind": @"hoverEnd"}];
        } else if ([kind isEqualToString:@"microphone"]) {
          // Use the actual recorder paths from the last evaluation, not guessed patch IDs.
          auto *root = testEvaluator->test_getEvalRootInstance();
          if (!root || root->existingEvalContainerCount() != 1) {
            return Fail(@"microphone input requires an evaluated document");
          }
          AudioMeteringInfo sample;
          sample.averagePowerLevel = ([event[@"level"] doubleValue] - 1.0) * 50.0;
          sample.peakPowerLevel = ([event[@"peak"] doubleValue] - 1.0) * 50.0;
          for (NSNumber *bin in event[@"spectrum"]) {
            sample.fftData.push_back(20.0 * std::log10(std::max(0.00001, bin.doubleValue)));
          }
          AudioMeteringInfoMap meters;
          for (const auto &[patchID, patch] : rootPatches) {
            if (static_cast<Builtin>(patch.builtin) != Builtin::MICROPHONE) {
              continue;
            }
            for (DEPortModel *output in patch.outputs) {
              if (output.tag != 20) {
                continue;
              }
              auto *port = root->evalContainer(0)->childEvalPort(patchID, output.identifier, false);
              if (!port) {
                continue;
              }
              const auto &loop = port->readLoop();
              for (LoopIndex index = 0; index < loop.size(); ++index) {
                const PatchIndexPath path = valueAtLoopIndex(loop, index);
                if (!path.empty()) {
                  meters.emplace(path, sample);
                }
              }
            }
          }
          if (meters.empty()) {
            return Fail(@"no active microphone metering source");
          }
          [evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
            input.audioMeteringInfos = meters;
          }];
          [normalizedEvents addObject:event];
        } else if ([kind isEqualToString:@"location"]) {
          double latitude = [event[@"latitude"] doubleValue];
          double longitude = [event[@"longitude"] doubleValue];
          [evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
            diamond::engine::LocationInfo locationInfo = {};
            locationInfo.authorized = true;
            locationInfo.latitude = latitude;
            locationInfo.longitude = longitude;
            input.locationInfo = locationInfo;
          }];
          [normalizedEvents addObject:@{
            @"kind": @"location",
            @"latitude": @(latitude),
            @"longitude": @(longitude),
          }];
        } else if ([kind isEqualToString:@"text"]) {
          NSString *text = event[@"text"];
          NSString *eventError = nil;
          if (![textInputDelegate insertText:text renderer:renderer errorMessage:&eventError]) {
            return Fail(eventError);
          }
          [normalizedEvents addObject:@{@"kind": @"text", @"text": text}];
        } else if ([kind isEqualToString:@"submit"]) {
          NSString *eventError = nil;
          if (![textInputDelegate pressEnterWithRenderer:renderer errorMessage:&eventError]) {
            return Fail(eventError);
          }
          [normalizedEvents addObject:@{@"kind": @"submit"}];
        } else {
          return Fail([NSString stringWithFormat:@"unhandled event kind %@", kind]);
        }
      }

      // Stationary holds persist; touch state is re-applied for the tick.
      setTouchesOnInput();

      double reportedDT = frameIndex == 0 ? (1.0 / 60.0) : (std::round([frame[@"dt"] doubleValue] * 1e9) / 1e9);
      const int64_t advanceNS = static_cast<int64_t>(std::llround(reportedDT * 1e9));
      timeProvider->advanceNanoseconds(advanceNS);

      __block BOOL frameDone = NO;
      __block BOOL frameCompleted = NO;
      [evaluator stepFrameForRenderers:@[ renderer ]
                            completion:^(BOOL completed) {
                              frameCompleted = completed;
                              frameDone = YES;
                            }
        frameWasDroppedButCanStepNow:nil];
      NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:120.0];
      while (!frameDone && [deadline timeIntervalSinceNow] > 0) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
      }
      if (!frameDone) {
        return Fail([NSString stringWithFormat:@"frame %zu timed out", frameIndex]);
      }
      if (testEvaluator->frameNumber() != frameIndex + 1) {
        return Fail(@"unexpected evaluator frame number");
      }
      if (!frameCompleted) {
        return Fail([NSString stringWithFormat:@"frame %zu was dropped or failed", frameIndex]);
      }

      // DREvaluator skips this feedback when camera and audio capture are disabled.
      [evaluator threadSafeAccessUserInput:^(id<DRRendererUserInput> input) {
        input.timedAssetInfos = renderer.timedAssetInfos;
      }];

      WaitForVideoPlayersReady(renderer, timedOutVideoURLs, 5.0);
      const RenderState &renderState = [evaluator renderState];
      PendingVideos pending;
      for (const auto &path : renderState.getVideoLayerPaths()) {
        const auto &layer = renderState.getLayerMustCheckIfValid(path);
        if (layer.isValid() && layer.video && layer.video->playbackType == VideoPlaybackType::SYNCHRONOUS &&
            localResources[@(layer.contents)].type == DEResourceTypeVideo) {
          NSURL *url = [renderer.mediaManager videoURLWithId:layer.contents];
          if (!url.isFileURL) {
            return Fail([NSString stringWithFormat:@"frame %zu missing synchronous video resource", frameIndex]);
          }
          pending.emplace(path, url);
        }
      }
      if (!pending.empty() &&
          (!SeekSynchronousVideos(renderer.outputView.layer, renderState, pending, frameIndex, CACurrentMediaTime() + 5.0) ||
           !pending.empty() || testEvaluator->frameNumber() != frameIndex + 1)) {
        return Fail([NSString stringWithFormat:@"frame %zu could not sample synchronous video", frameIndex]);
      }

      __block DRImage *image = nil;
      if (composited) {
        // The Viewer snapshots a copy of the evaluated tree. renderInContext: loses 3D transforms.
        __block BOOL finished = NO;
        [DROffscreenRendererImage imageOfRenderer:renderer scale:1.0 completion:^(DRImage *result) {
          image = result;
          finished = YES;
        }];
        NSDate *captureDeadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
        while (!finished && captureDeadline.timeIntervalSinceNow > 0) {
          CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, true);
        }
        if (!finished || testEvaluator->frameNumber() != frameIndex + 1) {
          return Fail([NSString stringWithFormat:@"frame %zu compositor timed out or advanced the evaluator", frameIndex]);
        }
      } else {
        image = [renderer imageFromRendererWithScale:1.0
                                             flipped:YES
                                       updateShadows:NO
                                shouldPauseExecution:NO
                                              opaque:YES
                                             maxSize:screenSize];
      }
      CGImageRef cgImage = image.CGImage;
      if (!cgImage) {
        return Fail([NSString stringWithFormat:@"frame %zu produced no image", frameIndex]);
      }
      const size_t pixelWidth = CGImageGetWidth(cgImage);
      const size_t pixelHeight = CGImageGetHeight(cgImage);
      if (pixelWidth == 0 || pixelHeight == 0) {
        return Fail([NSString stringWithFormat:@"frame %zu produced an empty image", frameIndex]);
      }
      NSMutableData *rgba = [NSMutableData dataWithLength:pixelWidth * pixelHeight * 4];
      CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
      CGContextRef context = CGBitmapContextCreate(rgba.mutableBytes,
                                                   pixelWidth,
                                                   pixelHeight,
                                                   8,
                                                   pixelWidth * 4,
                                                   colorSpace,
                                                   static_cast<CGBitmapInfo>(kCGImageAlphaPremultipliedLast) | kCGBitmapByteOrder32Big);
      CGColorSpaceRelease(colorSpace);
      if (!context) {
        return Fail([NSString stringWithFormat:@"frame %zu could not create bitmap context", frameIndex]);
      }
      CGContextSetBlendMode(context, kCGBlendModeCopy);
      CGContextDrawImage(context, CGRectMake(0, 0, pixelWidth, pixelHeight), cgImage);
      CGContextRelease(context);

      NSMutableArray<NSDictionary *> *layers = [NSMutableArray array];
      NSMutableSet<NSString *> *unavailable = [NSMutableSet set];
      std::function<void(const RenderLayerHierarchy &)> walk =
        [&](const RenderLayerHierarchy &hierarchy) {
          const RenderLayer &layer = renderState.getLayerMustCheckIfValid(hierarchy.layerPath);
          if (layer.isValid()) {
            const PatchID patchID = layer.layerPath.lastPatchID();
            auto nameIt = patchNames.find(patchID);
            NSString *name = @"";
            if (nameIt != patchNames.end()) {
              NSString *decoded = [NSString stringWithUTF8String:nameIt->second.c_str()];
              if (decoded) {
                name = decoded;
              }
            } else {
              [unavailable addObject:[NSString stringWithFormat:@"layers.%zu.name", layers.count]];
            }
            [layers addObject:@{
              @"name": name,
              @"source": rootPatches.count(patchID) ? @(patchID).stringValue : @"",
              @"instance": @(layer.layerPath.lastLoopIndex()),
              @"z": @(layer.position.z),
              @"pivotX": @(layer.pivot.x), @"pivotY": @(layer.pivot.y), @"pivotZ": @(layer.pivot.z),
              @"rotationX": @(layer.rotation.x), @"rotationY": @(layer.rotation.y), @"rotationZ": @(layer.rotation.z),
              @"scaleX": @(layer.scale.x), @"scaleY": @(layer.scale.y), @"scaleZ": @(layer.scale.z),
              // Origami reports the CALayer position. Tango reports the untransformed top left.
              @"x": @(layer.origin.x - layer.size.x * layer.pivot.x),
              @"y": @(layer.origin.y - layer.size.y * layer.pivot.y),
              @"width": @(layer.size.x),
              @"height": @(layer.size.y),
              @"opacity": @(layer.opacity),
            }];
          }
          for (const RenderLayerHierarchy &sub : hierarchy.sublayers) {
            walk(sub);
          }
          for (const RenderLayerHierarchy &mask : hierarchy.maskedLayers) {
            walk(mask);
          }
        };
      const RenderLayerHierarchy &rootHierarchy = renderState.rootHierarchy();
      for (const RenderLayerHierarchy &sub : rootHierarchy.sublayers) {
        walk(sub);
      }
      for (const RenderLayerHierarchy &mask : rootHierarchy.maskedLayers) {
        walk(mask);
      }

      auto *root = testEvaluator->test_getEvalRootInstance();
      if (!root || root->existingEvalContainerCount() != 1) {
        return Fail(@"expected a single evaluated root");
      }
      auto *container = root->evalContainer(0);
      NSMutableDictionary *ports = [NSMutableDictionary dictionary];
      NestedCapture nestedCapture{
        nestedPlans,
        rootPatches,
        container,
        testEvaluator->frameNumber(),
        frameIndex,
        ports,
        unavailable,
        reportedLayerHandles,
      };
      CaptureNestedState(nestedCapture, root);
      NSMutableArray *gestures = [NSMutableArray array];
      NSMutableArray *animations = [NSMutableArray array];
      for (const auto &[patchID, patch] : rootPatches) {
        const auto builtin = static_cast<Builtin>(patch.builtin);
        const bool gesture = IsGestureBuiltin(builtin);
        NSMutableDictionary *state = gesture || IsAnimationBuiltin(builtin) ? [NSMutableDictionary dictionary] : nil;
        for (DEPortModel *output in patch.outputs) {
          NSString *key = [NSString stringWithFormat:@"%llu:%llu",
                            static_cast<unsigned long long>(patchID),
                            static_cast<unsigned long long>(output.identifier)];
          // The test evaluator's convenience accessor substitutes a default
          // when the live port is missing. A default isn't an observation.
          const EvalPort *evalPort = container->childEvalPort(patchID, output.identifier, false);
          NSArray *values = nil;
          if (evalPort && evalPort->execPort() && evalPort->execPort()->isLayerValuePort()) {
            const char *reason = nullptr;
            values = EncodedLayerHandleValues(evalPort, container, rootPatches, testEvaluator->frameNumber(), &reason);
            if (!values) {
              NSString *report = [NSString stringWithFormat:@"%@ reason=%s", key, reason];
              if (![reportedLayerHandles containsObject:report]) {
                [reportedLayerHandles addObject:report];
                fprintf(stderr, "LayerHandle port=%s frame=%zu reason=%s\n", key.UTF8String, frameIndex, reason);
              }
            }
          } else {
            values = EncodedEvalPortValues(evalPort);
          }
          if (values) {
            ports[key] = values;
            state[key] = values;
          } else {
            [unavailable addObject:key];
          }
        }
        if (state) {
          if (!state.count || state.count != patch.outputs.count) {
            [unavailable addObject:gesture ? @"gestures" : @"animations"];
          }
          NSMutableArray *group = gesture ? gestures : animations;
          NSMutableDictionary *entry = [@{
            @"source": @(patch.identifier).stringValue,
            @"kind": @(patch.builtin).stringValue,
            @"state": state,
          } mutableCopy];
          NSString *layer = nil;
          if (gesture) {
            if (GestureLayerSource(patchID, patch, container, rootPatches, composition.root.layerHierarchy,
                                   testEvaluator->frameNumber(), &layer)) {
              entry[@"layer"] = layer;
            } else {
              [unavailable addObject:@"gestures"];
            }
          }
          [group addObject:entry];
        }
      }

      NSDictionary *frameJSON = @{
        @"width": @(pixelWidth),
        @"height": @(pixelHeight),
        @"dt": @(reportedDT),
        @"events": normalizedEvents,
        @"layers": layers,
        @"ports": ports,
        @"gestures": gestures,
        @"animations": animations,
        @"unavailable": [[unavailable allObjects] sortedArrayUsingSelector:@selector(compare:)],
      };

      NSString *baseName = [NSString stringWithFormat:@"%zu", frameIndex];
      NSString *rgbaPath = [outputDirPath stringByAppendingPathComponent:[baseName stringByAppendingString:@".rgba"]];
      NSString *jsonPath = [outputDirPath stringByAppendingPathComponent:[baseName stringByAppendingString:@".json"]];
      if (![rgba writeToFile:rgbaPath options:NSDataWritingWithoutOverwriting error:&error]) {
        return Fail([NSString stringWithFormat:@"could not write %@: %@", rgbaPath, error.localizedDescription]);
      }
      NSData *jsonData = [NSJSONSerialization dataWithJSONObject:frameJSON
                                                         options:NSJSONWritingSortedKeys
                                                           error:&error];
      if (!jsonData || ![jsonData writeToFile:jsonPath options:NSDataWritingWithoutOverwriting error:&error]) {
        return Fail([NSString stringWithFormat:@"could not write %@: %@", jsonPath, error.localizedDescription]);
      }
    }

    renderer.textInputDelegate = nil;
    (void)textInputDelegate;
    (void)fontManager;
    [evaluator tearDown];
    [renderer tearDown];
    [rendererEngineBridge disconnect];
    localRendererClientChannel->disconnect();
    localEngineChannel->disconnect();
    [engineBridge tearDown];
    if (![fileManager removeItemAtURL:bundleURL error:&error] ||
        ![fileManager removeItemAtURL:cacheDirectoryURL error:&error]) {
      return Fail(error.localizedDescription);
    }
    return 0;
  }
}
