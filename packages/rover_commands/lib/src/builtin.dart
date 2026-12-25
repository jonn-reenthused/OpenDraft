import 'commands/annotate.dart';
import 'commands/blocks.dart';
import 'commands/dimension.dart';
import 'commands/dynblock.dart';
import 'commands/hatch.dart';
import 'commands/properties.dart';
import 'commands/references.dart';
import 'commands/view3d.dart';
import 'commands/draw.dart';
import 'commands/info.dart';
import 'commands/layout.dart';
import 'commands/layer.dart';
import 'commands/materials.dart';
import 'commands/modify.dart';
import 'registry.dart';

/// A registry with all built-in commands and default aliases.
CommandRegistry createDefaultRegistry() {
  final r = CommandRegistry();
  registerDrawCommands(r);
  registerModifyCommands(r);
  registerInfoCommands(r);
  registerLayerCommands(r);
  registerMaterialCommands(r);
  registerAnnotateCommands(r);
  registerBlockCommands(r);
  registerDimensionCommands(r);
  registerHatchCommands(r);
  registerPropertyCommands(r);
  registerLayoutCommands(r);
  registerDynamicBlockCommands(r);
  registerReferenceCommands(r);
  registerView3DCommands(r);
  r.loadPgp(defaultPgp);
  return r;
}
