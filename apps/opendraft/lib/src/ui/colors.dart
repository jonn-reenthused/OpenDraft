import 'package:flutter/material.dart';
import 'package:rover_document/rover_document.dart';

Color aciColor(AcColor c) => Color(0xFF000000 | c.resolvedRgb);

/// A small swatch that opens an ACI color picker.
class ColorSwatchButton extends StatelessWidget {
  final AcColor color;
  final ValueChanged<AcColor> onChanged;
  final bool allowByLayer;
  const ColorSwatchButton({super.key, required this.color, required this.onChanged, this.allowByLayer = false});

  @override
  Widget build(BuildContext context) => MenuAnchor(
        menuChildren: [
          if (allowByLayer) MenuItemButton(onPressed: () => onChanged(AcColor.byLayer), child: const Text('ByLayer')),
          Padding(
            padding: const EdgeInsets.all(8),
            child: SizedBox(
              width: 200,
              child: Wrap(spacing: 4, runSpacing: 4, children: [
                for (final aci in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 30, 40, 50, 90, 130, 150, 170, 210, 250, 252])
                  InkWell(
                    onTap: () => onChanged(AcColor(aci)),
                    child: Tooltip(
                      message: 'ACI $aci',
                      child: Container(width: 22, height: 22, color: aciColor(AcColor(aci))),
                    ),
                  ),
              ]),
            ),
          ),
        ],
        builder: (context, controller, _) => InkWell(
          onTap: () => controller.isOpen ? controller.close() : controller.open(),
          child: Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: color.isByLayer ? null : aciColor(color),
              border: Border.all(color: Colors.white54),
            ),
            child: color.isByLayer ? const Center(child: Text('L', style: TextStyle(fontSize: 9))) : null,
          ),
        ),
      );
}
