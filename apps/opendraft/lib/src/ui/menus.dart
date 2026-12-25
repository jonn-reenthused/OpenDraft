import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A platform-neutral menu description rendered either as the macOS menu bar
/// or as an in-window Material menu bar.
class MenuEntry {
  final String label;
  final VoidCallback? onSelected;
  final SingleActivator? shortcut;
  final List<MenuEntry>? children;
  final bool divider;
  const MenuEntry(this.label, {this.onSelected, this.shortcut, this.children}) : divider = false;
  const MenuEntry.divider()
      : label = '',
        onSelected = null,
        shortcut = null,
        children = null,
        divider = true;
}

bool get _isMac => defaultTargetPlatform == TargetPlatform.macOS;

bool get useNativeMenus => _isMac && !kIsWeb;

/// Shortcut using Cmd on macOS and Ctrl elsewhere.
SingleActivator primaryShortcut(LogicalKeyboardKey key, {bool shift = false}) =>
    SingleActivator(key, meta: _isMac, control: !_isMac, shift: shift);

class AppMenus extends StatelessWidget {
  final List<MenuEntry> menus;
  final Widget child;
  const AppMenus({super.key, required this.menus, required this.child});

  @override
  Widget build(BuildContext context) {
    if (useNativeMenus) {
      return PlatformMenuBar(
        menus: [
          const PlatformMenu(label: 'OpenDraft', menus: [
            PlatformMenuItemGroup(members: [PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.about)]),
            PlatformMenuItemGroup(members: [PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.quit)]),
          ]),
          for (final m in menus) _platform(m) as PlatformMenu,
        ],
        child: child,
      );
    }
    return Column(children: [
      Row(children: [Expanded(child: MenuBar(children: [for (final m in menus) _material(m)]))]),
      Expanded(child: child),
    ]);
  }

  PlatformMenuItem _platform(MenuEntry m) {
    if (m.children != null) {
      final groups = <List<PlatformMenuItem>>[[]];
      for (final c in m.children!) {
        if (c.divider) {
          groups.add([]);
        } else {
          groups.last.add(_platform(c));
        }
      }
      return PlatformMenu(label: m.label, menus: [
        for (final g in groups.where((g) => g.isNotEmpty)) PlatformMenuItemGroup(members: g),
      ]);
    }
    return PlatformMenuItem(label: m.label, shortcut: m.shortcut, onSelected: m.onSelected);
  }

  Widget _material(MenuEntry m) {
    if (m.divider) return const Divider(height: 1);
    if (m.children != null) {
      return SubmenuButton(menuChildren: [for (final c in m.children!) _material(c)], child: Text(m.label));
    }
    return MenuItemButton(shortcut: m.shortcut, onPressed: m.onSelected, child: Text(m.label));
  }
}
