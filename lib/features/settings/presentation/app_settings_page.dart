// Pantalla principal del PRD 06: Configuración Global del Negocio.
//
// Layout:
//   - Sidebar (280px en desktop, drawer en mobile) con las 7 secciones.
//   - Contenido scrolleable con tarjetas por sección.
//   - Auto-save por campo con feedback discreto ("Guardado ✓").
//   - Banner de solo lectura si el usuario no es admin.
//
// No reemplaza la pantalla actual `SettingsPage` (perfil/sucursal/NCF).
// Vive en /configuracion/global y se accede vía botón en SettingsPage.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/env.dart';
import '../../../core/theme/tokens.dart';
import '../../../shared/tax/itbis_mode.dart';
import '../../../shared/widgets/app_snackbar.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/module_page.dart';
import '../../cash_register/data/cash_register_repository.dart';
import '../../cash_register/presentation/cash_register_form_dialog.dart';
import '../../cash_register/presentation/cash_register_providers.dart';
import '../../inventory/data/file_io_helper.dart';
import '../../inventory/data/inventory_repository.dart';
import '../../inventory/presentation/inventory_providers.dart';
import '../../shell/presentation/shell_providers.dart';
import '../data/app_settings.dart';
import 'app_settings_providers.dart';
import 'settings_providers.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

class AppSettingsPage extends ConsumerStatefulWidget {
  const AppSettingsPage({super.key});

  @override
  ConsumerState<AppSettingsPage> createState() => _AppSettingsPageState();
}

class _AppSettingsPageState extends ConsumerState<AppSettingsPage> {
  final _sectionKeys = <AppSettingsSection, GlobalKey>{
    for (final s in AppSettingsSection.values) s: GlobalKey(),
  };
  AppSettingsSection _activeSection = AppSettingsSection.companyInfo;
  String _saveStatus = '';
  bool _hasError = false;

  void _scrollTo(AppSettingsSection section) {
    setState(() => _activeSection = section);
    final key = _sectionKeys[section];
    final ctx = key?.currentContext;
    if (ctx != null) {
      // ModulePage usa CustomScrollView; Scrollable.ensureVisible busca el
      // scrollable ancestral por nosotros — no necesitamos un controller propio.
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
        alignment: 0.02,
      );
    }
  }

  Future<void> _save(String column, dynamic value) async {
    setState(() {
      _saveStatus = 'Guardando…';
      _hasError = false;
    });
    try {
      await ref
          .read(appSettingsProvider.notifier)
          .updateField(column, value);
      if (column == 'company_name') {
        await _branchFollowsCompany(value?.toString() ?? '');
      }
      if (!mounted) return;
      setState(() => _saveStatus = 'Guardado ✓');
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted && _saveStatus == 'Guardado ✓') {
          setState(() => _saveStatus = '');
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saveStatus = 'Error al guardar';
        _hasError = true;
      });
      AppSnackBar.error(context, 'No se pudo guardar', error);
    }
  }

  /// Busi Pos con una sola sucursal: la sucursal toma el nombre de la
  /// compañía. Si falla, el nombre de la compañía ya quedó guardado.
  Future<void> _branchFollowsCompany(String companyName) async {
    try {
      final renamed = await ref
          .read(companyBranchNameSyncProvider)
          .branchFollowsCompany(companyName);
      if (!renamed) return;
      ref.invalidate(shellBranchOptionsProvider);
      ref.invalidate(settingsDataProvider);
    } catch (error) {
      if (!mounted) return;
      AppSnackBar.error(
        context,
        'Se guardó el nombre de la compañía, pero no el de la sucursal',
        error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final settingsAsync = ref.watch(appSettingsProvider);
    final profileAsync = ref.watch(settingsDataProvider);
    final isAdmin = profileAsync.valueOrNull?.profile?.role == 'admin';

    return ModulePage(
      title: 'Configuración global',
      description:
          'Ajustes operativos del negocio. Los cambios se guardan al instante.',
      actions: [
        if (_saveStatus.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: AppTokens.s12),
            child: _SaveBadge(label: _saveStatus, isError: _hasError),
          ),
        OutlinedButton.icon(
          onPressed: () => context.push('/configuracion/cuenta'),
          icon: const Icon(Icons.person_outline, size: 18),
          label: const Text('Mi cuenta / NCF'),
        ),
        OutlinedButton.icon(
          onPressed: () =>
              ref.read(appSettingsProvider.notifier).refresh(),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Actualizar'),
        ),
      ],
      child: settingsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ErrorCard(
          message: loadErrorMessage('No se pudo cargar la configuración', error),
          onRetry: () => ref.read(appSettingsProvider.notifier).refresh(),
        ),
        data: (settings) => _Body(
          settings: settings,
          isReadOnly: !isAdmin,
          activeSection: _activeSection,
          sectionKeys: _sectionKeys,
          onSectionTap: _scrollTo,
          onSave: _save,
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({
    required this.settings,
    required this.isReadOnly,
    required this.activeSection,
    required this.sectionKeys,
    required this.onSectionTap,
    required this.onSave,
  });

  final AppSettings settings;
  final bool isReadOnly;
  final AppSettingsSection activeSection;
  final Map<AppSettingsSection, GlobalKey> sectionKeys;
  final ValueChanged<AppSettingsSection> onSectionTap;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 980;

    // ModulePage ya provee el scroll vertical (CustomScrollView), así que el
    // contenido sólo necesita ser un Column. Si fuera un ListView, Flutter se
    // queja de "Vertical viewport was given unbounded height".
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isReadOnly) const _ReadOnlyBanner(),
        _CompanyInfoSection(
          key: sectionKeys[AppSettingsSection.companyInfo],
          settings: settings,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const SizedBox(height: AppTokens.s24),
        _InventorySection(
          key: sectionKeys[AppSettingsSection.inventory],
          settings: settings,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const SizedBox(height: AppTokens.s24),
        _EmployeeSection(
          key: sectionKeys[AppSettingsSection.employee],
          settings: settings,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const SizedBox(height: AppTokens.s24),
        _TaxCurrencySection(
          key: sectionKeys[AppSettingsSection.taxCurrency],
          settings: settings,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const SizedBox(height: AppTokens.s24),
        _SalesReceiptSection(
          key: sectionKeys[AppSettingsSection.salesReceipt],
          settings: settings,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const SizedBox(height: AppTokens.s24),
        _ApplicationSection(
          key: sectionKeys[AppSettingsSection.application],
          settings: settings,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const SizedBox(height: AppTokens.s48),
      ],
    );

    if (!isWide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SectionDropdown(
            active: activeSection,
            onChanged: onSectionTap,
          ),
          const SizedBox(height: AppTokens.s12),
          content,
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Sidebar(
          active: activeSection,
          onTap: onSectionTap,
        ),
        const SizedBox(width: AppTokens.s24),
        Expanded(child: content),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Sidebar / Section navigator
// ─────────────────────────────────────────────────────────────────────────

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.active, required this.onTap});

  final AppSettingsSection active;
  final ValueChanged<AppSettingsSection> onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 280,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(AppTokens.s8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final section in AppSettingsSection.values)
                _SidebarItem(
                  section: section,
                  isActive: section == active,
                  onTap: () => onTap(section),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.section,
    required this.isActive,
    required this.onTap,
  });

  final AppSettingsSection section;
  final bool isActive;
  final VoidCallback onTap;

  static const _iconBySection = <AppSettingsSection, IconData>{
    AppSettingsSection.companyInfo: Icons.business_outlined,
    AppSettingsSection.inventory: Icons.inventory_2_outlined,
    AppSettingsSection.employee: Icons.badge_outlined,
    AppSettingsSection.taxCurrency: Icons.attach_money_outlined,
    AppSettingsSection.salesReceipt: Icons.receipt_long_outlined,
    AppSettingsSection.application: Icons.tune,
  };

  @override
  Widget build(BuildContext context) {
    final color = isActive ? AppTokens.primary : AppTokens.foreground;
    return Material(
      color: isActive ? AppTokens.primary.withValues(alpha: 0.08) : null,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.s12,
            vertical: AppTokens.s10,
          ),
          child: Row(
            children: [
              Icon(_iconBySection[section], size: 20, color: color),
              const SizedBox(width: AppTokens.s12),
              Expanded(
                child: Text(
                  section.title,
                  style: TextStyle(
                    color: color,
                    fontWeight:
                        isActive ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionDropdown extends StatelessWidget {
  const _SectionDropdown({required this.active, required this.onChanged});

  final AppSettingsSection active;
  final ValueChanged<AppSettingsSection> onChanged;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<AppSettingsSection>(
      initialValue: active,
      decoration: const InputDecoration(
        labelText: 'Sección',
        border: OutlineInputBorder(),
        isDense: true,
      ),
      items: [
        for (final s in AppSettingsSection.values)
          DropdownMenuItem(value: s, child: Text(s.title)),
      ],
      onChanged: (s) {
        if (s != null) onChanged(s);
      },
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Banners / badges
// ─────────────────────────────────────────────────────────────────────────

class _ReadOnlyBanner extends StatelessWidget {
  const _ReadOnlyBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppTokens.s16),
      padding: const EdgeInsets.all(AppTokens.s12),
      decoration: BoxDecoration(
        color: AppTokens.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppTokens.warning.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.lock_outline, color: AppTokens.warning),
          const SizedBox(width: AppTokens.s12),
          Expanded(
            child: Text(
              'Solo lectura: tu rol no puede modificar la configuración global. '
              'Pide a un administrador que haga los cambios.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

class _SaveBadge extends StatelessWidget {
  const _SaveBadge({required this.label, required this.isError});

  final String label;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final color = isError ? AppTokens.destructive : AppTokens.success;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.s10,
        vertical: AppTokens.s6,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.check_circle_outline,
            color: color,
            size: 16,
          ),
          const SizedBox(width: AppTokens.s6),
          Text(
            label,
            style: TextStyle(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Section card + reusable rows
// ─────────────────────────────────────────────────────────────────────────

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.section,
    required this.children,
  });

  final AppSettingsSection section;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.s20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              section.title,
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: AppTokens.s4),
            Text(
              section.description,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: AppTokens.mutedForeground,
                  ),
            ),
            const SizedBox(height: AppTokens.s16),
            const Divider(height: 1, color: AppTokens.border),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _SubHeader extends StatelessWidget {
  const _SubHeader(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: AppTokens.s16, bottom: AppTokens.s4),
      child: Text(
        label.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: AppTokens.mutedForeground,
              letterSpacing: 1.2,
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }
}

/// Pasos para que Chrome tampoco muestre SU ventana de impresión. Eso no lo
/// puede decidir la página: se configura una vez en cada caja.
class _DirectPrintChromeHelp extends StatelessWidget {
  const _DirectPrintChromeHelp();

  static const _steps = [
    'Imprime una factura normal y en la ventana de Chrome elige la impresora '
        'de la caja (y márgenes "Ninguno" para el ticket). Chrome recuerda esa '
        'elección. Pon también esa impresora como predeterminada en Windows.',
    'Cierra Chrome por completo.',
    'Clic derecho en el acceso directo de Chrome → Propiedades. En "Destino", '
        'al final y después de un espacio, agrega:  --kiosk-printing',
    'Abre el sistema desde ese acceso directo. Desde ahí todo imprime directo '
        'en la impresora elegida, sin ventana.',
  ];

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return Container(
      margin: const EdgeInsets.only(bottom: AppTokens.s8),
      padding: const EdgeInsets.all(AppTokens.s12),
      decoration: BoxDecoration(
        color: AppTokens.muted,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppTokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Para que Chrome tampoco muestre su ventana (una vez por caja):',
            style: small?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppTokens.s6),
          for (var i = 0; i < _steps.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppTokens.s4),
              child: Text('${i + 1}. ${_steps[i]}', style: small),
            ),
          Text(
            'Con --kiosk-printing todo sale por esa misma impresora: si la '
            'caja imprime ticket y A4 en impresoras distintas, la ventana de '
            'Chrome sigue siendo necesaria para cambiar de una a otra.',
            style: small?.copyWith(color: AppTokens.mutedForeground),
          ),
        ],
      ),
    );
  }
}

class _BoolRow extends StatelessWidget {
  const _BoolRow({
    required this.label,
    required this.value,
    required this.column,
    required this.isReadOnly,
    required this.onSave,
    this.helper,
  });

  final String label;
  final String? helper;
  final bool value;
  final String column;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.bodyMedium),
                if (helper != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      helper!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: AppTokens.mutedForeground,
                          ),
                    ),
                  ),
              ],
            ),
          ),
          Switch.adaptive(
            value: value,
            onChanged: isReadOnly ? null : (v) => onSave(column, v),
          ),
        ],
      ),
    );
  }
}

class _TextRow extends StatefulWidget {
  const _TextRow({
    required this.label,
    required this.value,
    required this.column,
    required this.isReadOnly,
    required this.onSave,
    this.hint,
    this.maxLength,
    this.uppercase = false,
    this.helper,
    this.maxLines = 1,
  });

  final String label;
  final String? value;
  final String? hint;
  final String? helper;
  final int? maxLength;
  final bool uppercase;
  final int maxLines;
  final String column;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  State<_TextRow> createState() => _TextRowState();
}

class _TextRowState extends State<_TextRow> {
  late final TextEditingController _ctrl;
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.value ?? '');
    _focus = FocusNode();
    _focus.addListener(_handleFocus);
  }

  @override
  void didUpdateWidget(covariant _TextRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && !_focus.hasFocus) {
      _ctrl.text = widget.value ?? '';
    }
  }

  void _handleFocus() {
    if (!_focus.hasFocus) {
      final newValue = _ctrl.text.trim();
      final original = widget.value ?? '';
      if (newValue != original) {
        widget.onSave(widget.column, newValue.isEmpty ? null : newValue);
      }
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_handleFocus);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.label, style: Theme.of(context).textTheme.bodyMedium),
          if (widget.helper != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                widget.helper!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppTokens.mutedForeground,
                    ),
              ),
            ),
          const SizedBox(height: AppTokens.s6),
          TextField(
            controller: _ctrl,
            focusNode: _focus,
            enabled: !widget.isReadOnly,
            maxLength: widget.maxLength,
            maxLines: widget.maxLines,
            keyboardType: widget.maxLines > 1
                ? TextInputType.multiline
                : null,
            inputFormatters: widget.uppercase
                ? [
                    FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
                    TextInputFormatter.withFunction(
                      (oldV, newV) => newV.copyWith(
                        text: newV.text.toUpperCase(),
                      ),
                    ),
                  ]
                : null,
            decoration: InputDecoration(
              isDense: true,
              hintText: widget.hint,
              border: const OutlineInputBorder(),
              counterText: '',
            ),
          ),
        ],
      ),
    );
  }
}

class _NumRow extends StatefulWidget {
  const _NumRow({
    required this.label,
    required this.value,
    required this.column,
    required this.isReadOnly,
    required this.onSave,
    this.min,
    this.max,
  });

  final String label;
  final num value;
  final num? min;
  final num? max;
  final String column;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  State<_NumRow> createState() => _NumRowState();
}

class _NumRowState extends State<_NumRow> {
  late final TextEditingController _ctrl;
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.value.toString());
    _focus = FocusNode();
    _focus.addListener(_handleFocus);
  }

  @override
  void didUpdateWidget(covariant _NumRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && !_focus.hasFocus) {
      _ctrl.text = widget.value.toString();
    }
  }

  void _handleFocus() {
    if (!_focus.hasFocus) {
      final parsed = num.tryParse(_ctrl.text.trim());
      if (parsed == null || parsed == widget.value) {
        _ctrl.text = widget.value.toString();
        return;
      }
      var clamped = parsed;
      if (widget.min != null && clamped < widget.min!) clamped = widget.min!;
      if (widget.max != null && clamped > widget.max!) clamped = widget.max!;
      _ctrl.text = clamped.toString();
      widget.onSave(widget.column, clamped);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_handleFocus);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s8),
      child: Row(
        children: [
          Expanded(
            child:
                Text(widget.label, style: Theme.of(context).textTheme.bodyMedium),
          ),
          const SizedBox(width: AppTokens.s12),
          SizedBox(
            width: 120,
            child: TextField(
              controller: _ctrl,
              focusNode: _focus,
              enabled: !widget.isReadOnly,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textAlign: TextAlign.end,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EnumRow<T> extends StatelessWidget {
  const _EnumRow({
    required this.label,
    required this.value,
    required this.options,
    required this.column,
    required this.isReadOnly,
    required this.onSave,
    this.helper,
  });

  final String label;
  final String? helper;
  final T value;
  final Map<T, String> options;
  final String column;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.bodyMedium),
                if (helper != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      helper!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: AppTokens.mutedForeground,
                          ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppTokens.s12),
          SizedBox(
            width: 240,
            child: DropdownButtonFormField<T>(
              // Un valor guardado que ya no está entre las opciones (p. ej.
              // "Pago móvil" como método por defecto) no debe romper la
              // pantalla: queda vacío hasta que se elija otro.
              initialValue: options.containsKey(value) ? value : null,
              isExpanded: true,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                for (final entry in options.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: isReadOnly
                  ? null
                  : (v) {
                      if (v != null) onSave(column, v);
                    },
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Sección 1: Información de la Compañía
// ─────────────────────────────────────────────────────────────────────────

class _CompanyInfoSection extends StatelessWidget {
  const _CompanyInfoSection({
    super.key,
    required this.settings,
    required this.isReadOnly,
    required this.onSave,
  });

  final AppSettings settings;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      section: AppSettingsSection.companyInfo,
      children: [
        _TextRow(
          label: 'Nombre de la compañía',
          value: settings.companyName,
          column: 'company_name',
          hint: 'Mi Negocio S.R.L.',
          helper: Env.syncsCompanyAndBranchName
              ? 'Sale en el encabezado de facturas, tickets, cotizaciones y '
                    'recibos. Con una sola sucursal, la sucursal lleva este '
                    'mismo nombre.'
              : 'Sale en el encabezado de facturas, tickets, cotizaciones '
                    'y recibos. Vacío = el nombre de la sucursal.',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Giro (debajo del nombre)',
          value: settings.companyTagline,
          column: 'company_tagline',
          hint: 'Diseño - Construcción - Consultoría de Obras Civiles',
          helper: 'Lo imprime la factura A4 clásica debajo del nombre.',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Razón social',
          value: settings.companyLegalName,
          column: 'company_legal_name',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'RNC',
          value: settings.companyTaxId,
          column: 'company_tax_id',
          maxLength: 11,
          helper: 'Formato RD: 9 u 11 dígitos.',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        // ── Datos para factura / cotización (formato A4) ──
        _TextRow(
          label: 'Dirección (factura/cotización)',
          value: settings.companyAddress,
          column: 'company_address',
          hint: 'Calle / sector\nCiudad, provincia',
          helper: 'Aparece en el encabezado. Una línea por renglón.',
          maxLines: 3,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Teléfono(s)',
          value: settings.companyPhone,
          column: 'company_phone',
          hint: '829-000-0000 / 809-000-0000',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Correo (factura/cotización)',
          value: settings.companyEmail,
          column: 'company_email',
          hint: 'ventas@minegocio.com',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Datos bancarios para pago',
          value: settings.companyBankInfo,
          column: 'company_bank_info',
          hint: 'BANCO POPULAR : 000000000 CUENTA CORRIENTE\n'
              'NOMBRE TITULAR   CEDULA: 000-0000000-0',
          helper: 'Bloque de pago al pie. Una línea por renglón.',
          maxLines: 3,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Firmante (nombre)',
          value: settings.companySignatoryName,
          column: 'company_signatory_name',
          hint: 'Nombre que va sobre la línea de firma',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Firmante (cargo)',
          value: settings.companySignatoryTitle,
          column: 'company_signatory_title',
          hint: 'Ej. Gerente de Finanzas',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Observación (factura/cotización)',
          value: settings.invoiceObservation,
          column: 'invoice_observation',
          helper: 'Texto opcional impreso en el bloque de observación.',
          maxLines: 2,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _BoolRow(
          label: 'Mostrar ITBIS en factura/cotización',
          value: settings.invoiceShowItbis,
          column: 'invoice_show_itbis',
          helper: 'Si se apaga, nunca se desglosa el ITBIS aunque los '
              'productos tengan tasa. Igual se oculta si ningún ítem lo lleva.',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _EnumRow<String>(
          label: 'Posición del logo en la factura A4',
          value: settings.invoiceLogoPosition,
          options: const {
            'left': 'Izquierda (por defecto)',
            'right': 'Derecha',
          },
          column: 'invoice_logo_position',
          helper: 'De qué lado del encabezado va el logo. El nombre de la '
              'empresa, la dirección, el correo, el teléfono y el RNC quedan '
              'centrados en cualquiera de las dos opciones. No afecta al '
              'ticket térmico.',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _EnumRow<String>(
          label: 'Formato de la factura A4',
          value: settings.invoiceA4Style,
          options: const {
            'standard': 'Estándar (por defecto)',
            'classic': 'Clásica: Cliente, Proyecto, Concepto y forma de pago',
          },
          column: 'invoice_a4_style',
          helper: 'La clásica pide Proyecto, Localización y Concepto al '
              'cobrar. Solo cambia la factura de venta A4; cotizaciones y '
              'ticket siguen igual.',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _CompanyLogoPicker(
          value: settings.companyLogoUrl,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _CompanyLogoPicker(
          value: settings.companyQrUrl,
          column: 'company_qr_url',
          label: 'Código QR (factura/cotización)',
          noun: 'QR',
          uploadKind: 'qr',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'URL del sello',
          value: settings.companyStampUrl,
          column: 'company_stamp_url',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
      ],
    );
  }
}

class _CompanyLogoPicker extends ConsumerStatefulWidget {
  const _CompanyLogoPicker({
    required this.value,
    required this.isReadOnly,
    required this.onSave,
    this.column = 'company_logo_url',
    this.label = 'Logo de la empresa',
    this.noun = 'logo',
    this.uploadKind = 'logo',
  });

  final String? value;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  /// Columna de app_settings donde se guarda el URL.
  final String column;

  /// Etiqueta arriba del control.
  final String label;

  /// Sustantivo para los botones (ej. "Cambiar logo", "No se pudo subir el QR").
  final String noun;

  /// Prefijo del archivo en Storage: `_company/[kind]-[timestamp].[ext]`.
  final String uploadKind;

  @override
  ConsumerState<_CompanyLogoPicker> createState() =>
      _CompanyLogoPickerState();
}

class _CompanyLogoPickerState extends ConsumerState<_CompanyLogoPicker> {
  bool _uploading = false;

  Future<void> _pickAndUpload() async {
    if (_uploading || widget.isReadOnly) return;
    final picked = await FileIoHelper.pickImage();
    if (picked == null || !mounted) return;

    setState(() => _uploading = true);
    try {
      final repo = ref.read(appSettingsRepositoryProvider);
      final url = await repo.uploadCompanyLogo(
        bytes: picked.bytes,
        extension: picked.extension,
        kind: widget.uploadKind,
      );
      if (!mounted) return;
      widget.onSave(widget.column, url);
    } catch (error) {
      if (!mounted) return;
      AppSnackBar.error(context, 'No se pudo subir el ${widget.noun}', error);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _clear() {
    if (widget.isReadOnly || _uploading) return;
    widget.onSave(widget.column, null);
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.value?.trim() ?? '';
    final hasImage = url.isNotEmpty;
    final disabled = widget.isReadOnly || _uploading;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.label,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: AppTokens.s6),
          Row(
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: AppTokens.muted,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppTokens.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: hasImage
                    ? Image.network(
                        url,
                        fit: BoxFit.cover,
                        cacheWidth: 144,
                        cacheHeight: 144,
                        errorBuilder: (_, _, _) => const Icon(
                          Icons.broken_image_outlined,
                          color: AppTokens.mutedForeground,
                        ),
                      )
                    : const Icon(
                        Icons.image_outlined,
                        color: AppTokens.mutedForeground,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    OutlinedButton.icon(
                      onPressed: disabled ? null : _pickAndUpload,
                      icon: _uploading
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.upload_outlined, size: 18),
                      label: Text(
                        _uploading
                            ? 'Subiendo…'
                            : (hasImage
                                ? 'Cambiar ${widget.noun}'
                                : 'Seleccionar ${widget.noun}'),
                      ),
                    ),
                    if (hasImage)
                      TextButton.icon(
                        onPressed: disabled ? null : _clear,
                        icon: const Icon(Icons.close, size: 16),
                        label: const Text('Quitar'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Sección 2: Inventario
// ─────────────────────────────────────────────────────────────────────────

class _InventorySection extends StatelessWidget {
  const _InventorySection({
    super.key,
    required this.settings,
    required this.isReadOnly,
    required this.onSave,
  });

  final AppSettings settings;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      section: AppSettingsSection.inventory,
      children: [
        _BoolRow(
          label: 'Marcar "es servicio" por defecto en artículos nuevos',
          column: 'inv_default_is_service',
          value: settings.invDefaultIsService,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _EnumRow<String>(
          label: 'Tipo de ITBIS en artículos nuevos',
          column: 'inv_default_itbis_mode',
          value: settings.invDefaultItbisMode,
          options: const {
            ItbisMode.regular: 'ITBIS regular',
            ItbisMode.norma0707: 'Norma 07-2007 (18% sobre el 10% del monto)',
          },
          helper: 'Con qué tipo arranca cada producto o servicio nuevo, '
              'también los que entran por Excel. Cada uno se puede cambiar '
              'en su ficha.',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _BoolRow(
          label: 'No permitir venta por debajo del costo',
          column: 'inv_disallow_below_cost',
          value: settings.invDisallowBelowCost,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _BoolRow(
          label: 'Trabajar con IMEI / números de serie',
          column: 'inv_imei_mode',
          value: settings.invImeiMode,
          isReadOnly: isReadOnly,
          onSave: onSave,
          helper: 'Para negocios de celulares: al vender un producto con '
              'IMEI registrados, se eligen cuáles equipos salen.',
        ),
        _BoolRow(
          label: 'No permitir venta de artículos sin stock',
          column: 'inv_disallow_no_stock',
          value: settings.invDisallowNoStock,
          isReadOnly: isReadOnly,
          onSave: onSave,
          helper: 'Bloquea vender y editar ventas cuando no hay stock. '
              'Apagado, las dos cosas se permiten y el stock queda en '
              'negativo.',
        ),
        _BoolRow(
          label: 'Permitir cambiar el stock desde "Editar producto"',
          column: 'inv_allow_product_stock_edit',
          value: settings.invAllowProductStockEdit,
          isReadOnly: isReadOnly,
          onSave: onSave,
          helper: 'Apagado (recomendado): el campo Stock viene bloqueado y '
              'el stock solo cambia con Compras o con "Ajustar stock", que '
              'deja en el historial quién lo hizo y por qué. Prendido, el '
              'cambio también queda como ajuste en el historial.',
        ),
        _BoolRow(
          label: 'Permitir escribir IMEIs desde "Editar producto"',
          column: 'inv_allow_product_imei_edit',
          value: settings.invAllowProductImeiEdit,
          isReadOnly: isReadOnly,
          onSave: onSave,
          helper: 'Apagado (recomendado): los IMEIs entran por Compras '
              '(con "Agregar IMEI en la compra" en el producto).',
        ),
        _PriceTypesEditor(
          values: settings.salePriceTypes,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _CategoriesEditor(isReadOnly: isReadOnly),
        _CashRegistersEditor(isReadOnly: isReadOnly),
        _TextRow(
          label: 'Correos para los cierres de caja',
          value: settings.raw['cash_closure_emails']?.toString(),
          column: 'cash_closure_emails',
          hint: 'dueno@minegocio.com, contador@minegocio.com',
          helper: 'Al cerrar una caja se envía el cuadre completo (PDF) a '
              'estos correos. Separa varios con coma (máximo 5). Vacío = no '
              'se envía.',
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Sección 3: Empleado
// ─────────────────────────────────────────────────────────────────────────

class _EmployeeSection extends StatelessWidget {
  const _EmployeeSection({
    super.key,
    required this.settings,
    required this.isReadOnly,
    required this.onSave,
  });

  final AppSettings settings;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      section: AppSettingsSection.employee,
      children: [
        _BoolRow(
          label: 'Seleccionar persona de ventas durante la venta',
          column: 'emp_pick_seller_during_sale',
          value: settings.empPickSellerDuringSale,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _BoolRow(
          label: 'El vendedor / mesero es requerido en la venta',
          column: 'emp_seller_required',
          value: settings.empSellerRequired,
          isReadOnly: isReadOnly,
          onSave: onSave,
          helper: 'No deja cobrar sin elegir el vendedor.',
        ),
        _EnumRow<String>(
          label: 'Vendedor por defecto',
          column: 'emp_default_seller',
          value: settings.empDefaultSeller,
          options: const {
            'logged_in_user': 'Usuario que inició sesión',
            'last_used': 'Último usado',
            'manual': 'Selección manual',
          },
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _NumRow(
          label: 'Tasa de comisión (%)',
          column: 'emp_commission_rate',
          value: settings.empCommissionRate,
          min: 0,
          max: 100,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _EnumRow<String>(
          label: 'Método de cálculo de comisión',
          column: 'emp_commission_method',
          value: settings.empCommissionMethod,
          options: const {
            'sale_price': 'Sobre precio de venta',
            'profit_margin': 'Sobre margen de ganancia',
            'total_sales': 'Sobre total de ventas',
          },
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Sección 4: Impuestos y Moneda
// ─────────────────────────────────────────────────────────────────────────

class _TaxCurrencySection extends StatelessWidget {
  const _TaxCurrencySection({
    super.key,
    required this.settings,
    required this.isReadOnly,
    required this.onSave,
  });

  final AppSettings settings;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      section: AppSettingsSection.taxCurrency,
      children: [
        const _SubHeader('Impuestos'),
        _BoolRow(
          label: 'Marcar "precio incluye impuestos" por defecto en artículos nuevos',
          column: 'tax_default_price_includes_tax',
          value: settings.taxDefaultPriceIncludesTax,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const _SubHeader('Moneda'),
        _TextRow(
          label: 'Símbolo de moneda',
          column: 'currency_symbol',
          value: settings.currencySymbol,
          maxLength: 5,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _NumRow(
          label: 'Número de decimales',
          column: 'currency_decimals',
          value: settings.currencyDecimals,
          min: 0,
          max: 4,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Separador de miles',
          column: 'currency_thousands_sep',
          value: settings.currencyThousandsSep,
          maxLength: 1,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Punto decimal',
          column: 'currency_decimal_point',
          value: settings.currencyDecimalPoint,
          maxLength: 1,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const SizedBox(height: AppTokens.s8),
        Text(
          'Denominaciones para arqueo: ${settings.currencyDenominations.length} configuradas. '
          'El editor visual llega en sub-fase 6.G.',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: AppTokens.mutedForeground,
              ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Sección 5: Ventas y Recibo (la más densa)
// ─────────────────────────────────────────────────────────────────────────

class _SalesReceiptSection extends StatelessWidget {
  const _SalesReceiptSection({
    super.key,
    required this.settings,
    required this.isReadOnly,
    required this.onSave,
  });

  final AppSettings settings;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      section: AppSettingsSection.salesReceipt,
      children: [
        const _SubHeader('Recibo · presentación'),
        _EnumRow<String>(
          label: 'Tamaño del texto del recibo',
          column: 'receipt_text_size',
          value: settings.receiptTextSize,
          options: const {
            'small': 'Pequeño',
            'normal': 'Normal',
            'large': 'Grande',
          },
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _BoolRow(
          label: 'Mostrar id del artículo en el recibo',
          column: 'receipt_show_item_id',
          value: settings.receiptShowItemId,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _BoolRow(
          label: 'Ocultar código de barras en recibos',
          column: 'receipt_hide_barcode',
          value: settings.receiptHideBarcode,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const _SubHeader('Recibo · comportamiento'),
        _BoolRow(
          label: 'Imprimir recibo después de venta',
          column: 'receipt_print_after_sale',
          value: settings.receiptPrintAfterSale,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _BoolRow(
          label: 'Impresión directa (sin vista previa)',
          helper: 'Facturas, recibos y reimpresiones van directo a la '
              'impresora, sin el cuadro de vista previa.',
          column: 'receipt_direct_print',
          value: settings.receiptDirectPrint,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        if (settings.receiptDirectPrint) const _DirectPrintChromeHelp(),
        const _SubHeader('Cliente y crédito'),
        _BoolRow(
          label: 'Requerir cliente para venta',
          column: 'customer_required_for_sale',
          value: settings.customerRequiredForSale,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _BoolRow(
          label: 'Permitir ventas a crédito',
          column: 'credit_allow_sales',
          value: settings.creditAllowSales,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _NumRow(
          label: 'Días de crédito por defecto',
          column: 'credit_default_days',
          value: settings.creditDefaultDays,
          min: 1,
          max: 365,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _NumRow(
          label: 'Avisar cuando faltan X días para vencer',
          column: 'credit_warn_days',
          value: settings.creditWarnDays,
          min: 0,
          max: 90,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const _SubHeader('Prefijos de documentos'),
        _TextRow(
          label: 'Prefijo de venta',
          column: 'prefix_sale',
          value: settings.prefixSale,
          maxLength: 10,
          uppercase: true,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _TextRow(
          label: 'Prefijo de nota de crédito',
          column: 'prefix_credit_note',
          value: settings.prefixCreditNote,
          maxLength: 10,
          uppercase: true,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        const _SubHeader('Métodos de pago'),
        _EnumRow<String>(
          label: 'Método de pago por defecto',
          column: 'payment_method_default',
          value: settings.paymentMethodDefault,
          // Los mismos métodos del cuadro de cobro del POS.
          options: const {
            'cash': 'Efectivo',
            'card': 'Tarjeta',
            'transfer': 'Transferencia',
            'other': 'Otro',
            'credit': 'Crédito',
          },
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        // Se cobra como una línea "Recargo por uso de tarjeta" en la factura.
        _NumRow(
          label: 'Recargo por pago con tarjeta (%) — 0 = sin recargo',
          column: 'card_surcharge_rate',
          value: settings.cardSurchargeRate,
          min: 0,
          max: 100,
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Sección 6: Aplicación
// ─────────────────────────────────────────────────────────────────────────

class _ApplicationSection extends StatelessWidget {
  const _ApplicationSection({
    super.key,
    required this.settings,
    required this.isReadOnly,
    required this.onSave,
  });

  final AppSettings settings;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      section: AppSettingsSection.application,
      children: [
        _EnumRow<String>(
          label: 'Formato de fecha',
          column: 'app_date_format',
          value: settings.appDateFormat,
          options: const {
            'dd-MM-yyyy': 'DD-MM-AAAA (RD)',
            'MM-dd-yyyy': 'MM-DD-AAAA (US)',
            'yyyy-MM-dd': 'AAAA-MM-DD (ISO)',
          },
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
        _EnumRow<String>(
          label: 'Formato de hora',
          column: 'app_time_format',
          value: settings.appTimeFormat,
          options: const {'12h': '12 horas', '24h': '24 horas'},
          isReadOnly: isReadOnly,
          onSave: onSave,
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Editor de tipos de precios (sale_price_types jsonb)
// ─────────────────────────────────────────────────────────────────────────

class _PriceTypesEditor extends StatefulWidget {
  const _PriceTypesEditor({
    required this.values,
    required this.isReadOnly,
    required this.onSave,
  });

  final List<dynamic> values;
  final bool isReadOnly;
  final void Function(String column, dynamic value) onSave;

  @override
  State<_PriceTypesEditor> createState() => _PriceTypesEditorState();
}

class _PriceTypesEditorState extends State<_PriceTypesEditor> {
  static const _column = 'sale_price_types';
  static const _maxItems = 10;
  late List<_PriceTypeItem> _items;
  int _nextId = 0;

  @override
  void initState() {
    super.initState();
    _items = _fromRemote(widget.values);
  }

  @override
  void didUpdateWidget(covariant _PriceTypesEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final remote = widget.values.map((v) => v.toString()).toList();
    final local = _items.map((i) => i.value).toList();
    if (!_listEquals(remote, local)) {
      setState(() => _items = _fromRemote(widget.values));
    }
  }

  List<_PriceTypeItem> _fromRemote(List<dynamic> raw) {
    return [
      for (final v in raw) _PriceTypeItem(id: _nextId++, value: v.toString()),
    ];
  }

  bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _persist() {
    final out = _items
        .map((i) => i.value.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    widget.onSave(_column, out);
  }

  void _onRowSubmit(int id, String newValue) {
    final idx = _items.indexWhere((i) => i.id == id);
    if (idx < 0) return;
    if (_items[idx].value == newValue) return;
    setState(() => _items[idx] = _items[idx].copyWith(value: newValue));
    _persist();
  }

  void _onAdd() {
    if (_items.length >= _maxItems) return;
    setState(() => _items.add(_PriceTypeItem(id: _nextId++, value: '')));
  }

  void _onDelete(int id) {
    setState(() => _items.removeWhere((i) => i.id == id));
    _persist();
  }

  void _onReorder(int oldIndex, int newIndex) {
    setState(() {
      if (newIndex > oldIndex) newIndex -= 1;
      final item = _items.removeAt(oldIndex);
      _items.insert(newIndex, item);
    });
    _persist();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Tipos de precios',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 2),
          Text(
            'Hasta $_maxItems listas de precios (p. ej. mayorista, VIP, '
            'distribuidor) que podrás asignar a los clientes. Cada tipo '
            'se mapea a uno de los niveles de precio del producto.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTokens.mutedForeground,
                ),
          ),
          const SizedBox(height: AppTokens.s8),
          const _PriceTypesHeader(),
          if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppTokens.s8),
              child: Text(
                'No hay tipos configurados.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppTokens.mutedForeground,
                    ),
              ),
            )
          else
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: _items.length,
              onReorder: widget.isReadOnly ? (_, _) {} : _onReorder,
              itemBuilder: (context, index) {
                final item = _items[index];
                return _PriceTypeRow(
                  key: ValueKey('price_type_${item.id}'),
                  index: index,
                  item: item,
                  isReadOnly: widget.isReadOnly,
                  onSubmit: (v) => _onRowSubmit(item.id, v),
                  onDelete: () => _onDelete(item.id),
                );
              },
            ),
          const SizedBox(height: AppTokens.s4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: (widget.isReadOnly || _items.length >= _maxItems)
                  ? null
                  : _onAdd,
              icon: const Icon(Icons.add, size: 18),
              label: Text(
                _items.length >= _maxItems
                    ? 'Máximo $_maxItems tipos'
                    : 'Añadir tipo',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PriceTypesHeader extends StatelessWidget {
  const _PriceTypesHeader();

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(
          color: AppTokens.mutedForeground,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
        );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.s4,
        vertical: AppTokens.s4,
      ),
      child: Row(
        children: [
          SizedBox(width: 32, child: Text('ESPECIE', style: style)),
          const SizedBox(width: AppTokens.s12),
          Expanded(child: Text('TIPO DE PRECIO', style: style)),
          const SizedBox(width: AppTokens.s12),
          SizedBox(
            width: 72,
            child: Text('BORRAR', style: style, textAlign: TextAlign.center),
          ),
        ],
      ),
    );
  }
}

class _PriceTypeItem {
  const _PriceTypeItem({required this.id, required this.value});
  final int id;
  final String value;
  _PriceTypeItem copyWith({String? value}) =>
      _PriceTypeItem(id: id, value: value ?? this.value);
}

// ─────────────────────────────────────────────────────────────────────────
// Editor de categorías de productos (tabla product_categories)
// ─────────────────────────────────────────────────────────────────────────

class _CategoriesEditor extends ConsumerStatefulWidget {
  const _CategoriesEditor({required this.isReadOnly});

  final bool isReadOnly;

  @override
  ConsumerState<_CategoriesEditor> createState() => _CategoriesEditorState();
}

class _CategoriesEditorState extends ConsumerState<_CategoriesEditor> {
  bool _adding = false;
  final _newNameCtrl = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _newNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _onCreate() async {
    final name = _newNameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _adding = false);
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(inventoryRepositoryProvider).createCategory(name);
      _newNameCtrl.clear();
      if (mounted) setState(() => _adding = false);
      ref.invalidate(inventoryCategoriesProvider);
    } catch (error) {
      if (!mounted) return;
      AppSnackBar.error(context, 'No se pudo crear', error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onRename(InventoryCategory cat, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed == cat.name) return;
    try {
      await ref
          .read(inventoryRepositoryProvider)
          .updateCategoryName(categoryId: cat.id, newName: trimmed);
      ref.invalidate(inventoryCategoriesProvider);
    } catch (error) {
      if (!mounted) return;
      AppSnackBar.error(context, 'No se pudo renombrar', error);
    }
  }

  Future<void> _onDelete(InventoryCategory cat) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar categoría'),
        content: Text(
          '¿Eliminar "${cat.name}"?\n\n'
          'Si tiene productos asignados se desactivará en su lugar '
          '(deja de aparecer en filtros pero los productos no se rompen).',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTokens.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final repo = ref.read(inventoryRepositoryProvider);
    try {
      await repo.deleteCategory(cat.id);
      ref.invalidate(inventoryCategoriesProvider);
    } on PostgrestException catch (e) {
      if (e.code == '23503') {
        try {
          await repo.setCategoryActive(categoryId: cat.id, isActive: false);
          ref.invalidate(inventoryCategoriesProvider);
          if (!mounted) return;
          AppSnackBar.info(
            context,
            'La categoría tenía productos. Se desactivó en su lugar.',
          );
        } catch (innerError) {
          if (!mounted) return;
          AppSnackBar.error(context, 'No se pudo desactivar', innerError);
        }
      } else {
        if (!mounted) return;
        AppSnackBar.error(context, 'No se pudo eliminar', e);
      }
    } catch (error) {
      if (!mounted) return;
      AppSnackBar.error(context, 'No se pudo eliminar', error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final categoriesAsync = ref.watch(inventoryCategoriesProvider);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Categorías de productos',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 2),
          Text(
            'Crea las categorías que usarás para clasificar tus productos. '
            'Si una tiene productos vinculados, eliminarla la desactiva en '
            'lugar de borrarla.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTokens.mutedForeground,
                ),
          ),
          const SizedBox(height: AppTokens.s8),
          categoriesAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: AppTokens.s8),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => Padding(
              padding: const EdgeInsets.symmetric(vertical: AppTokens.s8),
              child: Text(loadErrorMessage('No se pudieron cargar categorías', e)),
            ),
            data: (categories) {
              if (categories.isEmpty && !_adding) {
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: AppTokens.s8),
                  child: Text(
                    'No hay categorías. Añadí la primera con el botón de abajo.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppTokens.mutedForeground,
                        ),
                  ),
                );
              }
              return Column(
                children: [
                  for (final cat in categories)
                    _CategoryRow(
                      key: ValueKey('cat_${cat.id}'),
                      category: cat,
                      isReadOnly: widget.isReadOnly,
                      onRename: (v) => _onRename(cat, v),
                      onDelete: () => _onDelete(cat),
                    ),
                  if (_adding)
                    Padding(
                      padding:
                          const EdgeInsets.symmetric(vertical: AppTokens.s4),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _newNameCtrl,
                              autofocus: true,
                              enabled: !_busy,
                              decoration: const InputDecoration(
                                hintText: 'Ej: bebidas, repuestos…',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                              onSubmitted: (_) => _onCreate(),
                            ),
                          ),
                          const SizedBox(width: AppTokens.s8),
                          FilledButton(
                            onPressed: _busy ? null : _onCreate,
                            child: const Text('Añadir'),
                          ),
                          const SizedBox(width: 4),
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () {
                                    _newNameCtrl.clear();
                                    setState(() => _adding = false);
                                  },
                            child: const Text('Cancelar'),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: AppTokens.s4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: (widget.isReadOnly || _adding)
                  ? null
                  : () => setState(() => _adding = true),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Crear categoría'),
            ),
          ),
        ],
      ),
    );
  }
}

class _CategoryRow extends StatefulWidget {
  const _CategoryRow({
    super.key,
    required this.category,
    required this.isReadOnly,
    required this.onRename,
    required this.onDelete,
  });

  final InventoryCategory category;
  final bool isReadOnly;
  final ValueChanged<String> onRename;
  final VoidCallback onDelete;

  @override
  State<_CategoryRow> createState() => _CategoryRowState();
}

class _CategoryRowState extends State<_CategoryRow> {
  late TextEditingController _ctrl;
  late FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.category.name);
    _focus = FocusNode();
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(covariant _CategoryRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.category.name != widget.category.name &&
        !_focus.hasFocus) {
      _ctrl.text = widget.category.name;
    }
  }

  void _onFocus() {
    if (!_focus.hasFocus) {
      widget.onRename(_ctrl.text);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _ctrl,
              focusNode: _focus,
              enabled: !widget.isReadOnly,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onSubmitted: widget.onRename,
            ),
          ),
          const SizedBox(width: AppTokens.s8),
          IconButton(
            tooltip: 'Eliminar',
            onPressed: widget.isReadOnly ? null : widget.onDelete,
            icon: const Icon(
              Icons.delete_outline,
              size: 20,
              color: AppTokens.error,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Editor de cajas registradoras (tabla cash_registers + cash_register_users)
// ─────────────────────────────────────────────────────────────────────────

class _CashRegistersEditor extends ConsumerStatefulWidget {
  const _CashRegistersEditor({required this.isReadOnly});

  final bool isReadOnly;

  @override
  ConsumerState<_CashRegistersEditor> createState() =>
      _CashRegistersEditorState();
}

class _CashRegistersEditorState extends ConsumerState<_CashRegistersEditor> {
  bool _adding = false;
  final _newNameCtrl = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _newNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _onCreate() async {
    final name = _newNameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _adding = false);
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(cashRegisterRepositoryProvider).createCashRegister(name);
      _newNameCtrl.clear();
      if (mounted) setState(() => _adding = false);
      ref.invalidate(cashRegistersProvider);
      ref.invalidate(myCashRegistersProvider);
    } catch (error) {
      if (!mounted) return;
      AppSnackBar.error(context, 'No se pudo crear la caja', error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onRename(CashRegisterEntity caja, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed == caja.name) return;
    try {
      await ref.read(cashRegisterRepositoryProvider).renameCashRegister(
            cashRegisterId: caja.id,
            newName: trimmed,
          );
      ref.invalidate(cashRegistersProvider);
      ref.invalidate(myCashRegistersProvider);
    } catch (error) {
      if (!mounted) return;
      AppSnackBar.error(context, 'No se pudo renombrar', error);
    }
  }

  Future<void> _onDelete(CashRegisterEntity caja) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar caja'),
        content: Text(
          '¿Eliminar "${caja.name}"?\n\n'
          'Las sesiones históricas vinculadas se conservan. La caja deja '
          'de aparecer en el picker de apertura.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTokens.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await ref
          .read(cashRegisterRepositoryProvider)
          .deactivateCashRegister(caja.id);
      ref.invalidate(cashRegistersProvider);
      ref.invalidate(myCashRegistersProvider);
    } catch (error) {
      if (!mounted) return;
      AppSnackBar.error(context, 'No se pudo eliminar', error);
    }
  }

  /// Mismo cuadro de permisos que el selector de caja de Ventas: da y
  /// quita (antes quitar no hacía nada, paso 7).
  Future<void> _onAssignUsers(CashRegisterEntity caja) async {
    await editCashRegisterUsersWithDialog(context, caja);
  }

  @override
  Widget build(BuildContext context) {
    final cajasAsync = ref.watch(cashRegistersProvider);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Cajas registradoras',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 2),
          Text(
            'Crea las cajas físicas/lógicas de la sucursal y asigna qué '
            'usuarios pueden operar cada una. Al abrir una sesión, el '
            'cajero solo verá las cajas que tenga asignadas.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppTokens.mutedForeground,
                ),
          ),
          const SizedBox(height: AppTokens.s8),
          cajasAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: AppTokens.s8),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (e, _) => Padding(
              padding: const EdgeInsets.symmetric(vertical: AppTokens.s8),
              child: Text(loadErrorMessage('No se pudieron cargar cajas', e)),
            ),
            data: (cajas) {
              if (cajas.isEmpty && !_adding) {
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: AppTokens.s8),
                  child: Text(
                    'No hay cajas. Añadí la primera con el botón de abajo.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppTokens.mutedForeground,
                        ),
                  ),
                );
              }
              return Column(
                children: [
                  for (final caja in cajas)
                    _CashRegisterRow(
                      key: ValueKey('caja_${caja.id}'),
                      caja: caja,
                      isReadOnly: widget.isReadOnly,
                      onRename: (v) => _onRename(caja, v),
                      onDelete: () => _onDelete(caja),
                      onAssign: () => _onAssignUsers(caja),
                    ),
                  if (_adding)
                    Padding(
                      padding:
                          const EdgeInsets.symmetric(vertical: AppTokens.s4),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _newNameCtrl,
                              autofocus: true,
                              enabled: !_busy,
                              decoration: const InputDecoration(
                                hintText: 'Ej: Caja Principal, Mostrador 2…',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                              onSubmitted: (_) => _onCreate(),
                            ),
                          ),
                          const SizedBox(width: AppTokens.s8),
                          FilledButton(
                            onPressed: _busy ? null : _onCreate,
                            child: const Text('Añadir'),
                          ),
                          const SizedBox(width: 4),
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () {
                                    _newNameCtrl.clear();
                                    setState(() => _adding = false);
                                  },
                            child: const Text('Cancelar'),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: AppTokens.s4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: (widget.isReadOnly || _adding)
                  ? null
                  : () => setState(() => _adding = true),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Crear caja'),
            ),
          ),
        ],
      ),
    );
  }
}

class _CashRegisterRow extends StatefulWidget {
  const _CashRegisterRow({
    super.key,
    required this.caja,
    required this.isReadOnly,
    required this.onRename,
    required this.onDelete,
    required this.onAssign,
  });

  final CashRegisterEntity caja;
  final bool isReadOnly;
  final ValueChanged<String> onRename;
  final VoidCallback onDelete;
  final VoidCallback onAssign;

  @override
  State<_CashRegisterRow> createState() => _CashRegisterRowState();
}

class _CashRegisterRowState extends State<_CashRegisterRow> {
  late TextEditingController _ctrl;
  late FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.caja.name);
    _focus = FocusNode();
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(covariant _CashRegisterRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.caja.name != widget.caja.name && !_focus.hasFocus) {
      _ctrl.text = widget.caja.name;
    }
  }

  void _onFocus() {
    if (!_focus.hasFocus) {
      widget.onRename(_ctrl.text);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final usersCount = widget.caja.assignedUserIds.length;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _ctrl,
              focusNode: _focus,
              enabled: !widget.isReadOnly,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onSubmitted: widget.onRename,
            ),
          ),
          const SizedBox(width: AppTokens.s8),
          OutlinedButton.icon(
            onPressed: widget.isReadOnly ? null : widget.onAssign,
            icon: const Icon(Icons.people_outline, size: 16),
            label: Text(
              usersCount == 0
                  ? 'Sin usuarios'
                  : usersCount == 1
                      ? '1 usuario'
                      : '$usersCount usuarios',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Eliminar caja',
            onPressed: widget.isReadOnly ? null : widget.onDelete,
            icon: const Icon(
              Icons.delete_outline,
              size: 20,
              color: AppTokens.error,
            ),
          ),
        ],
      ),
    );
  }
}

class _PriceTypeRow extends StatefulWidget {
  const _PriceTypeRow({
    super.key,
    required this.index,
    required this.item,
    required this.isReadOnly,
    required this.onSubmit,
    required this.onDelete,
  });

  final int index;
  final _PriceTypeItem item;
  final bool isReadOnly;
  final ValueChanged<String> onSubmit;
  final VoidCallback onDelete;

  @override
  State<_PriceTypeRow> createState() => _PriceTypeRowState();
}

class _PriceTypeRowState extends State<_PriceTypeRow> {
  late final TextEditingController _ctrl;
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.item.value);
    _focus = FocusNode()..addListener(_handleFocus);
  }

  @override
  void didUpdateWidget(covariant _PriceTypeRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.value != widget.item.value && !_focus.hasFocus) {
      _ctrl.text = widget.item.value;
    }
  }

  void _handleFocus() {
    if (!_focus.hasFocus) {
      final v = _ctrl.text.trim();
      if (v != widget.item.value) widget.onSubmit(v);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_handleFocus);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: ReorderableDragStartListener(
              index: widget.index,
              enabled: !widget.isReadOnly,
              child: const MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Icon(
                  Icons.unfold_more,
                  size: 20,
                  color: AppTokens.mutedForeground,
                ),
              ),
            ),
          ),
          const SizedBox(width: AppTokens.s12),
          Expanded(
            child: TextField(
              controller: _ctrl,
              focusNode: _focus,
              enabled: !widget.isReadOnly,
              onSubmitted: (v) => widget.onSubmit(v.trim()),
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
                hintText: 'p. ej. mayorista',
              ),
            ),
          ),
          const SizedBox(width: AppTokens.s12),
          SizedBox(
            width: 72,
            child: TextButton(
              onPressed: widget.isReadOnly ? null : widget.onDelete,
              style: TextButton.styleFrom(
                foregroundColor: AppTokens.destructive,
                padding: EdgeInsets.zero,
              ),
              child: const Text('Borrar'),
            ),
          ),
        ],
      ),
    );
  }
}
