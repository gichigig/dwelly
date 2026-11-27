import 'dart:convert';

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:realestate/core/services/intercepted_client.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/models/user.dart';
import '../../../core/errors/ui_error.dart';
import '../../../core/services/api_service.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/cache_service.dart' as app_cache;
import '../../../core/services/device_rental_cache_service.dart';
import '../../../core/services/device_location_service.dart';
import '../../../core/services/data_saver_service.dart';
import '../../../core/services/premium_service.dart';
import '../../../core/services/theme_service.dart';
import '../../../core/services/user_preferences_service.dart';
import '../../../core/data/kenya_locations.dart';
import '../../../core/widgets/auth_bottom_sheets.dart';
import '../../../core/widgets/auth_gate_card.dart';
import '../../../core/widgets/dwelly_services_icon.dart';
import '../../../core/widgets/full_screen_image_avatar.dart';
import 'rental_alerts_page.dart';
import 'house_search_help_page.dart';
import 'premium_page.dart';
import 'notification_settings_page.dart';
import '../../helper/presentation/helper_jobs_page.dart';
import 'security_center_page.dart';
import 'security_setup_wizard_page.dart';
import 'privacy_personalization_page.dart';
import 'reports_safety_center_page.dart';
import 'cache_management_page.dart';
import 'about_developer_page.dart';
import '../../helper/presentation/helper_hub_page.dart';
import '../../helper/presentation/services_list_page.dart';
import '../../landlord/presentation/landlord_page.dart';
import 'package:realestate/core/widgets/dwelly_orbiting_loader.dart';

enum _SecurityWizardPromptAction { setupNow, remindLater }

class AccountPage extends StatefulWidget {
  final VoidCallback? onNavigateToSaved;
  final VoidCallback? onNavigateToInbox;
  final ValueChanged<bool>? onTenantModeChanged;

  const AccountPage({
    super.key,
    this.onNavigateToSaved,
    this.onNavigateToInbox,
    this.onTenantModeChanged,
  });

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  String _resolveDonationUrl() {
    String baseUrl = 'https://ishinadwelly.com/payments/mpesa';
    const override = String.fromEnvironment(
      'REALADMIN_DONATION_URL',
      defaultValue: '',
    );
    if (override.isNotEmpty) {
      baseUrl = override;
    }

    final token = AuthService.token;
    if (token != null) {
      return '$baseUrl?token=$token';
    }
    return baseUrl;
  }

  Future<void> _openDonationPage() async {
    if (!AuthService.isLoggedIn) {
      showLoginBottomSheet(context, onSuccess: () {});
      return;
    }

    final uri = Uri.parse(_resolveDonationUrl());
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to open donation page.')),
      );
    }
  }

  static const String _securityWizardNextPromptPrefix =
      'security_setup_next_prompt_at_user_';
  static const Duration _securityWizardSnoozeDuration = Duration(days: 3);
  bool _securityCheckInFlight = false;
  DeviceLocationResult? _cachedDeviceLocation;
  bool _hasPendingProfileLocation = false;
  String _cacheSizeStr = 'Calculating...';
  int _totalCacheBytes = 0;
  bool _dataSaverEnabled = true;
  bool _useTikTokStyle = false;

  @override
  void initState() {
    super.initState();
    _loadLocalLocationFallback();
    _calculateCacheSize();
    _loadDataSaverPreference();
    _loadTikTokStylePreference();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeAutoOpenSecurityWizard();
    });
    PremiumService.premiumPageEnabled.addListener(_onPremiumPageEnabledChanged);
  }

  @override
  void dispose() {
    PremiumService.premiumPageEnabled.removeListener(
      _onPremiumPageEnabledChanged,
    );
    super.dispose();
  }

  void _onPremiumPageEnabledChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadLocalLocationFallback() async {
    final pending = await DeviceLocationService.getPendingProfileLocation();
    if (!mounted) return;
    setState(() {
      _cachedDeviceLocation = null;
      _hasPendingProfileLocation = pending != null && pending.isNotEmpty;
    });
  }

  // Top-level function for the background isolate
  int _calcDirSize(String dirPath) {
    int total = 0;
    final dir = Directory(dirPath);
    if (dir.existsSync()) {
      try {
        for (final entity in dir.listSync(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is File) {
            try {
              total += entity.lengthSync();
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
    return total;
  }

  Future<void> _calculateCacheSize() async {
    try {
      final tempDir = await getTemporaryDirectory();

      // Offload to a background isolate to prevent UI freezing
      final totalSize = await compute(_calcDirSize, tempDir.path);

      if (!mounted) return;
      setState(() {
        _totalCacheBytes = totalSize;
        if (totalSize < 1024 * 1024) {
          _cacheSizeStr = '${(totalSize / 1024).toStringAsFixed(1)} KB';
        } else if (totalSize < 1024 * 1024 * 1024) {
          _cacheSizeStr =
              '${(totalSize / (1024 * 1024)).toStringAsFixed(1)} MB';
        } else {
          _cacheSizeStr =
              '${(totalSize / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _cacheSizeStr = 'Unknown size';
          _totalCacheBytes = 0;
        });
      }
    }
  }

  Future<void> _loadDataSaverPreference() async {
    final enabled = await DataSaverService.instance.isEnabled();
    if (!mounted) return;
    setState(() => _dataSaverEnabled = enabled);
  }

  Future<void> _toggleDataSaver(bool enabled) async {
    setState(() => _dataSaverEnabled = enabled);
    await DataSaverService.instance.setEnabled(enabled);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          enabled
              ? 'Data Saver is on. Image prefetch is minimized.'
              : 'Data Saver is off. Faster image prefetch is enabled.',
        ),
      ),
    );
  }

  Future<void> _loadTikTokStylePreference() async {
    final prefs = await UserPreferencesService.getInstance();
    if (!mounted) return;
    setState(() => _useTikTokStyle = prefs.useTikTokStyle);
  }

  Future<void> _toggleTikTokStyle(bool enabled) async {
    setState(() => _useTikTokStyle = enabled);
    final prefs = await UserPreferencesService.getInstance();
    await prefs.setUseTikTokStyle(enabled);
  }

  Future<void> _maybeAutoOpenSecurityWizard() async {
    if (_securityCheckInFlight || !AuthService.isLoggedIn) {
      return;
    }

    final token = AuthService.token;
    final user = AuthService.currentUser;
    if (token == null || user == null) {
      return;
    }

    _securityCheckInFlight = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final promptKey = '$_securityWizardNextPromptPrefix${user.id}';
      final nextPromptRaw = prefs.getString(promptKey);
      if (nextPromptRaw != null) {
        final nextPromptAt = DateTime.tryParse(nextPromptRaw);
        if (nextPromptAt != null && DateTime.now().isBefore(nextPromptAt)) {
          return;
        }
      }

      final response = await http.get(
        Uri.parse('${ApiService.baseUrl}/auth/security/methods'),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (response.statusCode != 200) {
        return;
      }

      final isIncomplete = _isSecuritySetupIncomplete(
        jsonDecode(response.body) as Map<String, dynamic>,
      );
      if (!isIncomplete || !mounted) {
        await prefs.remove(promptKey);
        return;
      }

      final action = await showDialog<_SecurityWizardPromptAction>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Secure your account'),
          content: const Text(
            'Set up Authenticator, recovery codes, and passkey to protect your account.',
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(
                  dialogContext,
                  _SecurityWizardPromptAction.remindLater,
                );
              },
              child: const Text('Remind me in 3 days'),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(
                  dialogContext,
                  _SecurityWizardPromptAction.setupNow,
                );
              },
              child: const Text('Set up now'),
            ),
          ],
        ),
      );
      if (action != _SecurityWizardPromptAction.setupNow) {
        await prefs.setString(
          promptKey,
          DateTime.now().add(_securityWizardSnoozeDuration).toIso8601String(),
        );
        return;
      }

      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const SecuritySetupWizardPage()),
      );
      if (!mounted) return;

      final recheckResponse = await http.get(
        Uri.parse('${ApiService.baseUrl}/auth/security/methods'),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (recheckResponse.statusCode != 200) {
        await prefs.setString(
          promptKey,
          DateTime.now().add(_securityWizardSnoozeDuration).toIso8601String(),
        );
        return;
      }

      final stillIncomplete = _isSecuritySetupIncomplete(
        jsonDecode(recheckResponse.body) as Map<String, dynamic>,
      );
      if (stillIncomplete) {
        await prefs.setString(
          promptKey,
          DateTime.now().add(_securityWizardSnoozeDuration).toIso8601String(),
        );
      } else {
        await prefs.remove(promptKey);
      }
      setState(() {});
    } catch (_) {
      // Silent fail: account page should still load if security pre-check fails.
    } finally {
      _securityCheckInFlight = false;
    }
  }

  bool _isSecuritySetupIncomplete(Map<String, dynamic> data) {
    final totpEnabled = data['totpEnabled'] == true;
    final recoveryRemaining =
        (data['recoveryCodesRemaining'] as num?)?.toInt() ?? 0;
    final passkeys = data['passkeys'] as List<dynamic>? ?? const [];
    return !totpEnabled || recoveryRemaining <= 0 || passkeys.isEmpty;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: AuthService.isLoggedIn
            ? _buildLoggedInView()
            : _buildLoginView(),
      ),
    );
  }

  Widget _buildLoginView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            "Account",
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 32),
          AuthGateCard(
            title: 'Welcome!',
            subtitle:
                'Sign in or create an account to save your favorite listings and chat with owners',
            onSignIn: () => _showLoginDialog(context),
            onCreateAccount: () => _showSignupDialog(context),
          ),
          const SizedBox(height: 24),
          _buildAppearanceCard(context),
          const SizedBox(height: 16),
          _buildCacheStorageItem(),
          _buildDataSaverToggleItem(),
          _buildTikTokStyleToggleItem(),
        ],
      ),
    );
  }

  Widget _buildLoggedInView() {
    final user = AuthService.currentUser!;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            "Account",
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 24),

          // Profile Card
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: () => _showEditProfileDialog(context),
                    child: Stack(
                      children: [
                        FullScreenImageAvatar(
                          radius: 36,
                          backgroundColor: Theme.of(context).primaryColor,
                          avatarUrl: user.avatarUrl,
                          fallbackWidget: Text(
                            user.firstName.isNotEmpty
                                ? user.firstName[0].toUpperCase()
                                : '?',
                            style: const TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: 0,
                          right: 0,
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: Colors.white,
                                width: 1.5,
                              ),
                            ),
                            child: const Icon(
                              Icons.camera_alt,
                              color: Colors.white,
                              size: 14,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          user.fullName,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          user.email,
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey[600],
                          ),
                        ),
                        if (user.authProvider.toUpperCase() == 'GOOGLE')
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              'Signed in with Google',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey[500],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.edit),
                    onPressed: () => _showEditProfileDialog(context),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),

          // Location Section
          _buildSectionTitle('Location'),
          _buildLocationCard(user),
          const SizedBox(height: 16),

          // FYP Preferences Section
          _buildSectionTitle('For You Feed'),
          _buildFypPreferencesCard(user),
          const SizedBox(height: 16),

          // Menu Items
          _buildSectionTitle('Account'),
          _buildMenuItem(
            icon: Icons.person,
            title: 'Edit Profile',
            onTap: () => _showEditProfileDialog(context),
          ),
          if (!AuthService.isTenantMode &&
              PremiumService.isPremiumPageVisible())
            _buildMenuItem(
              icon: Icons.workspace_premium,
              title: 'Dwelly Premium',
              subtitle: _premiumSubtitle(user),
              onTap: () {
                Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const PremiumPage()));
              },
            ),
          if (!AuthService.isTenantMode)
            _buildMenuItem(
              icon: Icons.bookmark,
              title: 'Saved Listings',
              onTap: () {
                widget.onNavigateToSaved?.call();
              },
            ),

          _buildMenuItem(
            icon: AuthService.isTenantMode
                ? Icons.home_work
                : Icons.home_work_outlined,
            title: AuthService.isTenantMode
                ? 'Exit Tenant Mode'
                : 'Tenant Mode',
            subtitle: AuthService.isTenantMode
                ? 'Restore full navigation, explore rentals and ads'
                : 'Simplified view for active tenants (Inbox & Account only, ad-free)',
            onTap: () async {
              final newMode = !AuthService.isTenantMode;
              await AuthService.setTenantMode(newMode);
              if (mounted) {
                setState(() {});
                widget.onTenantModeChanged?.call(newMode);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      newMode
                          ? 'Tenant Mode enabled: showing Inbox & Account only (no ads)'
                          : 'Standard Mode restored',
                    ),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            },
          ),

          _buildMenuItem(
            icon: Icons.cleaning_services_rounded,
            title: 'Dwelly Home Services Hub',
            subtitle: 'Movers, gas delivery, water delivery, mama fua & more',
            onTap: () {
              DwellyServicesQuickSheet.show(context);
            },
          ),
          _buildMenuItem(
            icon: Icons.handyman,
            title: 'Helper Hub',
            subtitle: 'Find a helper or become one',
            onTap: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const HelperHubPage()));
            },
          ),
          _buildMenuItem(
            icon: Icons.real_estate_agent,
            title: user.primaryRole == 'landlord'
                ? 'Landlord Dashboard'
                : 'Become a Landlord',
            subtitle: 'Manage properties with RealAdmin',
            onTap: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const LandlordPage()));
            },
          ),
          _buildMenuItem(
            icon: Icons.notifications_active,
            title: 'Rental Alerts',
            subtitle: 'Get notified about new listings',
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (context) => const RentalAlertsPage(),
                ),
              );
            },
          ),
          _buildMenuItem(
            icon: Icons.flag_outlined,
            title: 'Reports & Safety',
            subtitle: 'Reports, outcomes and appeals',
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (context) => const ReportsSafetyCenterPage(),
                ),
              );
            },
          ),
          _buildMenuItem(
            icon: Icons.security,
            title: 'Security Center',
            subtitle: 'Password, devices and account deletion',
            onTap: () {
              Navigator.of(context)
                  .push(
                    MaterialPageRoute(
                      builder: (context) => const SecurityCenterPage(),
                    ),
                  )
                  .then((_) {
                    if (mounted) {
                      setState(() {});
                    }
                  });
            },
          ),
          _buildMenuItem(
            icon: Icons.work,
            title: 'Helpers & Payment History',
            subtitle: 'See who you hired, when, and payment history',
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (context) => const HelperJobsPage()),
              );
            },
          ),
          _buildMenuItem(
            icon: Icons.notifications,
            title: 'Notification Settings',
            onTap: () => _showNotificationSettingsDialog(context),
          ),
          _buildMenuItem(
            icon: Icons.privacy_tip_outlined,
            title: 'Privacy & Personalization',
            subtitle: 'Ads, analytics and recommendation history',
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (context) => const PrivacyPersonalizationPage(),
                ),
              );
            },
          ),
          if (!AuthService.isTenantMode &&
              PremiumService.isPremiumPageVisible())
            _buildMenuItem(
              icon: Icons.workspace_premium,
              title: user.isPremiumActive ? 'Premium Active' : 'Go Premium',
              subtitle: user.isPremiumActive
                  ? 'Expires ${_formatDate(user.premiumExpiresAt)}'
                  : 'KES 300 for 30 days',
              color: const Color(0xFF7C4DFF),
              onTap: () {
                Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const PremiumPage()));
              },
            ),
          _buildCacheStorageItem(),
          _buildDataSaverToggleItem(),
          _buildTikTokStyleToggleItem(),
          _buildMenuItem(
            icon: Icons.dark_mode_outlined,
            title: 'Appearance',
            subtitle: _themeLabel(ThemeService.instance.mode),
            onTap: () => _showThemeSheet(context),
          ),
          _buildMenuItem(
            icon: Icons.help,
            title: 'Help & Support',
            onTap: () => _showHelpDialog(context),
          ),
          _buildMenuItem(
            icon: Icons.favorite,
            title: 'Support Dwelly',
            subtitle: 'Donate via M-Pesa',
            color: const Color(0xFF4CAF50),
            onTap: _openDonationPage,
          ),
          _buildMenuItem(
            icon: Icons.info,
            title: 'About',
            onTap: () => _showAboutDialog(context),
          ),
          _buildMenuItem(
            icon: Icons.code,
            title: 'About Developer',
            subtitle:
                'Reach out for website, software or mobile app development',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AboutDeveloperPage()),
            ),
          ),
          const Divider(height: 32),
          _buildMenuItem(
            icon: Icons.logout,
            title: 'Sign Out',
            color: Colors.red,
            onTap: () => _signOut(context),
          ),
        ],
      ),
    );
  }

  Widget _buildMenuItem({
    required IconData icon,
    required String title,
    required VoidCallback onTap,
    Color? color,
    String? subtitle,
  }) {
    return ListTile(
      leading: Icon(icon, color: color ?? Colors.grey[700]),
      title: Text(title, style: TextStyle(fontSize: 16, color: color)),
      subtitle: subtitle != null
          ? Text(
              subtitle,
              style: TextStyle(fontSize: 12, color: Colors.grey[500]),
            )
          : null,
      trailing: Icon(Icons.chevron_right, color: Colors.grey[400]),
      onTap: onTap,
    );
  }

  Widget _buildCacheStorageItem() {
    // 250 MB max for the visual bar (250 * 1024 * 1024 bytes)
    const double maxVisualBytes = 250 * 1024 * 1024;
    double progress = _totalCacheBytes / maxVisualBytes;
    if (progress > 1.0) progress = 1.0;

    return InkWell(
      onTap: () async {
        await Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const CacheManagementPage()));
        _calculateCacheSize();
        _loadDataSaverPreference();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Icon(
              Icons.delete_sweep,
              color: Theme.of(context).iconTheme.color ?? Colors.grey[700],
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Clear device cache',
                    style: TextStyle(fontSize: 16),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '$_cacheSizeStr stored on device',
                    style: TextStyle(fontSize: 12, color: Colors.grey[500]),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 6,
                      backgroundColor: Theme.of(
                        context,
                      ).colorScheme.surfaceContainerHighest,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        progress > 0.8
                            ? Colors.red
                            : Theme.of(context).primaryColor,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Icon(Icons.chevron_right, color: Colors.grey[400]),
          ],
        ),
      ),
    );
  }

  Widget _buildDataSaverToggleItem() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: SwitchListTile.adaptive(
        secondary: Icon(
          Icons.data_saver_on_outlined,
          color: Theme.of(context).iconTheme.color ?? Colors.grey[700],
        ),
        title: const Text('Data Saver'),
        subtitle: const Text(
          'Default is ON. Turn OFF to allow thumbnail prefetch for faster browsing.',
          style: TextStyle(fontSize: 12),
        ),
        value: _dataSaverEnabled,
        onChanged: _toggleDataSaver,
      ),
    );
  }

  String _premiumSubtitle(User user) {
    if (PremiumService.isPremiumActive()) {
      final expiresAt = user.premiumExpiresAt;
      if (expiresAt != null) {
        final date =
            '${expiresAt.day.toString().padLeft(2, '0')}/'
            '${expiresAt.month.toString().padLeft(2, '0')}/'
            '${expiresAt.year}';
        return 'Active until $date';
      }
      return 'Premium active';
    }
    return 'KES 300 for 30 days';
  }

  Widget _buildAppearanceCard(BuildContext context) {
    final mode = ThemeService.instance.mode;

    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ListTile(
        leading: Icon(Icons.dark_mode_outlined, color: Colors.grey[700]),
        title: const Text('Appearance'),
        subtitle: Text(_themeLabel(mode)),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _showThemeSheet(context),
      ),
    );
  }

  String _themeLabel(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.system:
        return 'Use device setting';
      case ThemeMode.light:
        return 'Light';
      case ThemeMode.dark:
        return 'Dark';
    }
  }

  String _formatDate(DateTime? dateTime) {
    if (dateTime == null) return 'soon';
    final year = dateTime.year.toString().padLeft(4, '0');
    final month = dateTime.month.toString().padLeft(2, '0');
    final day = dateTime.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  void _showThemeSheet(BuildContext context) {
    final themeService = ThemeService.instance;

    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) {
          Future<void> updateMode(ThemeMode mode) async {
            await themeService.setMode(mode);
            setModalState(() {});
            if (mounted) setState(() {});
          }

          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(
              16,
              16,
              16,
              MediaQuery.paddingOf(context).bottom + 24,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey[300],
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Appearance',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Choose your preferred theme',
                  style: TextStyle(color: Colors.grey),
                ),
                const SizedBox(height: 12),
                RadioListTile<ThemeMode>(
                  title: const Text('Use device setting'),
                  value: ThemeMode.system,
                  groupValue: themeService.mode,
                  onChanged: (mode) => mode != null ? updateMode(mode) : null,
                  contentPadding: EdgeInsets.zero,
                ),
                RadioListTile<ThemeMode>(
                  title: const Text('Light'),
                  value: ThemeMode.light,
                  groupValue: themeService.mode,
                  onChanged: (mode) => mode != null ? updateMode(mode) : null,
                  contentPadding: EdgeInsets.zero,
                ),
                RadioListTile<ThemeMode>(
                  title: const Text('Dark'),
                  value: ThemeMode.dark,
                  groupValue: themeService.mode,
                  onChanged: (mode) => mode != null ? updateMode(mode) : null,
                  contentPadding: EdgeInsets.zero,
                ),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8, top: 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: Colors.grey[600],
        ),
      ),
    );
  }

  Widget _buildLocationCard(User user) {
    final hasProfileLocation = user.hasLocation;
    final hasCachedLocation = _cachedDeviceLocation?.hasLocationData == true;
    final displayLocation = hasProfileLocation
        ? user.formattedLocation
        : hasCachedLocation
        ? _cachedDeviceLocation!.detailedDisplayName
        : 'Not set';

    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).primaryColor.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    Icons.location_on,
                    color: Theme.of(context).primaryColor,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Your Location',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        displayLocation,
                        style: TextStyle(
                          color: hasProfileLocation || hasCachedLocation
                              ? Colors.grey[700]
                              : Colors.grey[500],
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.edit),
                  onPressed: () => _showLocationSettingsSheet(context),
                ),
              ],
            ),
            if (!user.hasLocation) ...[
              const SizedBox(height: 12),
              Text(
                hasCachedLocation
                    ? (_hasPendingProfileLocation
                          ? 'Detected on this device. Sync will happen after sign-in refresh.'
                          : 'Using your last device location until profile sync completes.')
                    : 'Set your location to see nearby rentals in your feed',
                style: TextStyle(color: Colors.grey[500], fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFypPreferencesCard(User user) {
    final hasWards = user.fypWards.isNotEmpty;
    final hasNicknames = user.fypNicknames.isNotEmpty;

    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.orange.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Icon(Icons.tune, color: Colors.orange, size: 24),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Feed Preferences',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Customize your rental feed',
                        style: TextStyle(color: Colors.grey, fontSize: 14),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.edit),
                  onPressed: () => _showFypSettingsSheet(context),
                ),
              ],
            ),
            if (hasWards || hasNicknames) ...[
              const SizedBox(height: 12),
              const Divider(),
              const SizedBox(height: 8),
              if (hasWards) ...[
                Text(
                  'Preferred Wards (${user.fypWards.length}/5)',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey[600],
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: user.fypWards
                      .map(
                        (ward) => Chip(
                          label: Text(
                            ward,
                            style: const TextStyle(fontSize: 12),
                          ),
                          backgroundColor: Theme.of(
                            context,
                          ).primaryColor.withOpacity(0.1),
                          visualDensity: VisualDensity.compact,
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 12),
              ],
              if (hasNicknames) ...[
                Text(
                  'Area Nicknames (${user.fypNicknames.length})',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey[600],
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: user.fypNicknames
                      .map(
                        (nickname) => Chip(
                          label: Text(
                            nickname,
                            style: const TextStyle(fontSize: 12),
                          ),
                          backgroundColor: Colors.orange.withOpacity(0.1),
                          visualDensity: VisualDensity.compact,
                        ),
                      )
                      .toList(),
                ),
              ],
            ] else ...[
              const SizedBox(height: 12),
              Text(
                'Add your preferred areas to see relevant rentals in your feed',
                style: TextStyle(color: Colors.grey[500], fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _showLocationSettingsSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.9,
        child: _LocationSettingsSheet(
          user: AuthService.currentUser!,
          onSave: (updatedUser) async {
            await AuthService.updateUser(updatedUser);
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }

  void _showFypSettingsSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => _FypSettingsSheet(
        user: AuthService.currentUser!,
        onSave: (updatedUser) async {
          await AuthService.updateUser(updatedUser);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _buildTikTokStyleToggleItem() {
    // Temporarily hidden UI button (architecture preserved for future re-enablement)
    return const SizedBox.shrink();
  }

  void _showNotificationSettingsDialog(BuildContext context) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const NotificationSettingsPage()));
  }

  void _showHelpDialog(BuildContext context) {
    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Help & Support',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 24),
              ListTile(
                leading: const Icon(Icons.email),
                title: const Text('Contact Support'),
                subtitle: const Text('ngangabildad@gmail.com'),
                contentPadding: EdgeInsets.zero,
                onTap: () {
                  Navigator.pop(context);
                  launchUrl(Uri.parse('mailto:ngangabildad@gmail.com'));
                },
              ),
              ListTile(
                leading: const Icon(Icons.phone),
                title: const Text('Call Us'),
                subtitle: const Text('+254 768 311 755'),
                contentPadding: EdgeInsets.zero,
                onTap: () {
                  Navigator.pop(context);
                  launchUrl(Uri.parse('tel:+254768311755'));
                },
              ),
              ListTile(
                leading: const Icon(Icons.question_answer),
                title: const Text('FAQs'),
                subtitle: const Text('Find answers to common questions'),
                contentPadding: EdgeInsets.zero,
                onTap: () {
                  Navigator.pop(context);
                  launchUrl(
                    Uri.parse('https://www.ishinadwelly.com/faqs'),
                    mode: LaunchMode.externalApplication,
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.privacy_tip),
                title: const Text('Privacy Policy'),
                contentPadding: EdgeInsets.zero,
                onTap: () {
                  Navigator.pop(context);
                  launchUrl(
                    Uri.parse('https://www.ishinadwelly.com/privacy-policy'),
                    mode: LaunchMode.externalApplication,
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.description),
                title: const Text('Terms of Service'),
                contentPadding: EdgeInsets.zero,
                onTap: () {
                  Navigator.pop(context);
                  launchUrl(
                    Uri.parse(
                      'https://www.ishinadwelly.com/terms-and-conditions',
                    ),
                    mode: LaunchMode.externalApplication,
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('Platform Scope'),
                subtitle: const Text(
                  'Discover rentals, ads, and lost IDs. No in-app payments.',
                ),
                contentPadding: EdgeInsets.zero,
              ),
              const SizedBox(height: 16),
            ],
          ),
      ),
    );
  }

  void _showAboutDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.home, color: Colors.deepPurple),
            SizedBox(width: 8),
            Text('Dwelly'),
          ],
        ),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Version 1.0.0'),
            SizedBox(height: 16),
            Text(
              'Find rentals, discover ads, and use lost ID upload/search workflows. Browse listings, save favorites, and connect directly with property owners.',
            ),
            SizedBox(height: 12),
            Text(
              'Dwelly does not process rent or in-app payments.',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            SizedBox(height: 16),
            Text(
              '© 2026 Dwelly. All rights reserved.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _showLoginDialog(BuildContext context) {
    showLoginBottomSheet(
      context,
      onSuccess: () {
        setState(() {});
        _loadLocalLocationFallback();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _maybeAutoOpenSecurityWizard();
        });
      },
    );
  }

  void _showSignupDialog(BuildContext context) {
    showSignupBottomSheet(
      context,
      onSuccess: () {
        setState(() {});
        _loadLocalLocationFallback();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _maybeAutoOpenSecurityWizard();
        });
      },
    );
  }

  void _showEditProfileDialog(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => _EditProfileForm(
        user: AuthService.currentUser!,
        onSuccess: () {
          Navigator.pop(context);
          setState(() {});
        },
      ),
    );
  }

  Future<void> _signOut(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign Out'),
        content: const Text('Are you sure you want to sign out?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sign Out'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await AuthService.logout();
      setState(() {});
    }
  }
}

class _EditProfileForm extends StatefulWidget {
  final User user;
  final VoidCallback onSuccess;

  const _EditProfileForm({required this.user, required this.onSuccess});

  @override
  State<_EditProfileForm> createState() => _EditProfileFormState();
}

class _EditProfileFormState extends State<_EditProfileForm> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _firstNameController;
  late final TextEditingController _lastNameController;
  late final TextEditingController _phoneController;
  bool _isLoading = false;
  bool _isUploadingAvatar = false;
  String? _avatarUrl;
  String? _error;

  @override
  void initState() {
    super.initState();
    _firstNameController = TextEditingController(text: widget.user.firstName);
    _lastNameController = TextEditingController(text: widget.user.lastName);
    _phoneController = TextEditingController(text: widget.user.phone ?? '');
    _avatarUrl = widget.user.avatarUrl;
  }

  @override
  void dispose() {
    _firstNameController.dispose();
    _lastNameController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  Future<void> _pickAndUploadAvatar({required ImageSource source}) async {
    try {
      final picker = ImagePicker();
      final pickedFile = await picker.pickImage(
        source: source,
        maxWidth: 600,
        maxHeight: 600,
        imageQuality: 75,
      );
      if (pickedFile == null || !mounted) return;

      setState(() {
        _isUploadingAvatar = true;
        _error = null;
      });

      final file = File(pickedFile.path);
      final url = await ApiService.uploadFile(
        file,
        '/files/upload',
        token: AuthService.token,
      );

      if (!mounted) return;
      setState(() {
        _avatarUrl = url;
        _isUploadingAvatar = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isUploadingAvatar = false;
        _error =
            'Failed to upload photo: ${e.toString().replaceAll('Exception: ', '')}';
      });
    }
  }

  void _showAvatarOptions() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('Choose from Gallery'),
              onTap: () {
                Navigator.pop(ctx);
                _pickAndUploadAvatar(source: ImageSource.gallery);
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt),
              title: const Text('Take Photo'),
              onTap: () {
                Navigator.pop(ctx);
                _pickAndUploadAvatar(source: ImageSource.camera);
              },
            ),
            if (_avatarUrl != null && _avatarUrl!.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.delete, color: Colors.red),
                title: const Text(
                  'Remove Photo',
                  style: TextStyle(color: Colors.red),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() {
                    _avatarUrl = '';
                  });
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      await AuthService.updateProfile(
        firstName: _firstNameController.text.trim(),
        lastName: _lastNameController.text.trim(),
        phone: _phoneController.text.trim().isEmpty
            ? null
            : _phoneController.text.trim(),
        avatarUrl: _avatarUrl,
      );
      widget.onSuccess();
    } catch (e) {
      if (!mounted || isSilentError(e)) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallbackMessage: 'Failed to update profile.',
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(
        parent: BouncingScrollPhysics(),
      ),
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom +
            MediaQuery.paddingOf(context).bottom +
            24,
      ),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Edit Profile',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 20),
            Center(
              child: Stack(
                children: [
                  GestureDetector(
                    onTap: _isUploadingAvatar ? null : _showAvatarOptions,
                    child: FullScreenImageAvatar(
                      radius: 46,
                      backgroundColor: Theme.of(context).primaryColor,
                      avatarUrl: _avatarUrl,
                      fallbackWidget: _isUploadingAvatar
                          ? const DwellyOrbitingLoader(glowColor: Colors.white)
                          : Text(
                              widget.user.firstName.isNotEmpty
                                  ? widget.user.firstName[0].toUpperCase()
                                  : '?',
                              style: const TextStyle(
                                fontSize: 32,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                    ),
                  ),
                  Positioned(
                    bottom: 0,
                    right: 0,
                    child: GestureDetector(
                      onTap: _isUploadingAvatar ? null : _showAvatarOptions,
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.primary,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black26,
                              blurRadius: 4,
                              offset: Offset(0, 2),
                            ),
                          ],
                        ),
                        child: _isUploadingAvatar
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: DwellyOrbitingLoader(),
                              )
                            : const Icon(
                                Icons.camera_alt,
                                color: Colors.white,
                                size: 16,
                              ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton.icon(
                onPressed: _isUploadingAvatar ? null : _showAvatarOptions,
                icon: const Icon(Icons.add_a_photo_outlined, size: 18),
                label: Text(
                  (_avatarUrl != null && _avatarUrl!.isNotEmpty)
                      ? 'Change Profile Photo'
                      : 'Add Profile Photo',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red[50],
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.error, color: Colors.red[700]),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error!,
                        style: TextStyle(color: Colors.red[700]),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _firstNameController,
                    decoration: InputDecoration(
                      labelText: 'First Name',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Required';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _lastNameController,
                    decoration: InputDecoration(
                      labelText: 'Last Name',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Required';
                      }
                      return null;
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _phoneController,
              decoration: InputDecoration(
                labelText: 'Phone Number (Optional)',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              keyboardType: TextInputType.phone,
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: (_isLoading || _isUploadingAvatar) ? null : _save,
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: _isLoading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: DwellyOrbitingLoader(),
                      )
                    : const Text(
                        'Save Changes',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Location Settings Sheet
class _LocationSettingsSheet extends StatefulWidget {
  final User user;
  final Function(User) onSave;

  const _LocationSettingsSheet({required this.user, required this.onSave});

  @override
  State<_LocationSettingsSheet> createState() => _LocationSettingsSheetState();
}

class _LocationSettingsSheetState extends State<_LocationSettingsSheet> {
  bool _isLoading = false;
  bool _isDetecting = false;
  DeviceLocationResult? _detectedLocation;

  String? _ward;
  String? _constituency;
  String? _county;
  String? _areaName;

  @override
  void initState() {
    super.initState();
    _ward = widget.user.locationWard;
    _constituency = widget.user.locationConstituency;
    _county = widget.user.locationCounty;
    _areaName = widget.user.locationAreaName;
  }

  Future<void> _detectLocation() async {
    if (!mounted) return;
    setState(() => _isDetecting = true);

    try {
      final result = await DeviceLocationService.getCurrentLocation();

      if (result.success && result.hasLocationData) {
        setState(() {
          _detectedLocation = result;
          _ward = result.ward;
          _constituency = result.constituency;
          _county = result.county;
          _areaName = result.areaName;
        });
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(result.errorMessage ?? 'Could not detect location'),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to detect location')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isDetecting = false);
      }
    }
  }

  Future<void> _save() async {
    if (!mounted) return;
    setState(() => _isLoading = true);

    try {
      final updatedUser = widget.user.copyWith(
        locationWard: _ward,
        locationConstituency: _constituency,
        locationCounty: _county,
        locationAreaName: _areaName,
        locationLatitude: _detectedLocation?.latitude,
        locationLongitude: _detectedLocation?.longitude,
      );

      await widget.onSave(updatedUser);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to save: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomPadding),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(
          parent: BouncingScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Your Location',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Set your location to see nearby rentals in your feed',
              style: TextStyle(color: Colors.grey[600]),
            ),
            const SizedBox(height: 24),

            // Detect location button
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isDetecting ? null : _detectLocation,
                icon: _isDetecting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: DwellyOrbitingLoader(),
                      )
                    : const Icon(Icons.my_location),
                label: Text(
                  _isDetecting ? 'Detecting...' : 'Detect My Location',
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),

            if (_ward != null || _constituency != null || _county != null) ...[
              const SizedBox(height: 24),
              const Divider(),
              const SizedBox(height: 16),

              // Detected/Set location display
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(context).primaryColor.withOpacity(0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Theme.of(context).primaryColor.withOpacity(0.2),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.check_circle,
                          color: Theme.of(context).primaryColor,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'Location Set',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (_areaName != null)
                      _buildLocationRow('Area', _areaName!),
                    if (_ward != null) _buildLocationRow('Ward', _ward!),
                    if (_constituency != null)
                      _buildLocationRow('Constituency', _constituency!),
                    if (_county != null) _buildLocationRow('County', _county!),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed:
                    (_ward != null ||
                            _constituency != null ||
                            _county != null) &&
                        !_isLoading
                    ? _save
                    : null,
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: _isLoading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: DwellyOrbitingLoader(),
                      )
                    : const Text(
                        'Save Location',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildLocationRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: TextStyle(color: Colors.grey[600], fontSize: 14),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}

// FYP (For You Page) Settings Sheet
class _FypSettingsSheet extends StatefulWidget {
  final User user;
  final Function(User) onSave;

  const _FypSettingsSheet({required this.user, required this.onSave});

  @override
  State<_FypSettingsSheet> createState() => _FypSettingsSheetState();
}

class _FypSettingsSheetState extends State<_FypSettingsSheet> {
  bool _isLoading = false;
  final _nicknameController = TextEditingController();
  final _wardSearchController = TextEditingController();

  late List<String> _selectedWards;
  late List<String> _selectedNicknames;
  List<LocationSearchResult> _wardSuggestions = [];

  @override
  void initState() {
    super.initState();
    _selectedWards = List.from(widget.user.fypWards);
    _selectedNicknames = List.from(widget.user.fypNicknames);
  }

  @override
  void dispose() {
    _nicknameController.dispose();
    _wardSearchController.dispose();
    super.dispose();
  }

  void _onWardSearchChanged(String query) {
    if (query.length < 2) {
      setState(() => _wardSuggestions = []);
      return;
    }

    final results = KenyaLocations.searchLocations(query)
        .where(
          (r) => r.type == LocationType.ward || r.type == LocationType.area,
        )
        .take(10)
        .toList();

    setState(() => _wardSuggestions = results);
  }

  void _addWard(LocationSearchResult location) {
    final wardName = location.ward ?? location.name;

    if (_selectedWards.length >= 5) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Maximum 5 wards allowed')));
      return;
    }

    if (!_selectedWards.contains(wardName)) {
      setState(() {
        _selectedWards.add(wardName);
        _wardSearchController.clear();
        _wardSuggestions = [];
      });
    }
  }

  void _removeWard(String ward) {
    setState(() => _selectedWards.remove(ward));
  }

  void _addNickname() {
    final nickname = _nicknameController.text.trim();
    if (nickname.isEmpty) return;

    if (!_selectedNicknames.contains(nickname)) {
      setState(() {
        _selectedNicknames.add(nickname);
        _nicknameController.clear();
      });
    }
  }

  void _removeNickname(String nickname) {
    setState(() => _selectedNicknames.remove(nickname));
  }

  Future<void> _save() async {
    setState(() => _isLoading = true);

    try {
      final updatedUser = widget.user.copyWith(
        fypWards: _selectedWards,
        fypNicknames: _selectedNicknames,
      );

      await widget.onSave(updatedUser);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Failed to save: $e')));
      }
    } finally {
      setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomPadding),
      child: DraggableScrollableSheet(
        initialChildSize: 0.85,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (context, scrollController) => SingleChildScrollView(
          controller: scrollController,
          physics: const AlwaysScrollableScrollPhysics(
            parent: BouncingScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            MediaQuery.paddingOf(context).bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Feed Preferences',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Text(
                'Customize your feed to see rentals in your preferred areas',
                style: TextStyle(color: Colors.grey[600]),
              ),
              const SizedBox(height: 24),

              // Preferred Wards Section
              Row(
                children: [
                  const Icon(Icons.location_city, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    'Preferred Wards (${_selectedWards.length}/5)',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Select up to 5 wards to prioritize in your feed',
                style: TextStyle(color: Colors.grey[600], fontSize: 13),
              ),
              const SizedBox(height: 12),

              // Ward search field
              TextField(
                controller: _wardSearchController,
                onChanged: _onWardSearchChanged,
                decoration: InputDecoration(
                  hintText: 'Search for a ward...',
                  prefixIcon: const Icon(Icons.search),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  filled: true,
                  fillColor: Theme.of(context).brightness == Brightness.dark
                      ? Theme.of(
                          context,
                        ).colorScheme.surfaceContainerHighest.withOpacity(0.55)
                      : Colors.grey[100],
                ),
              ),

              // Ward suggestions
              if (_wardSuggestions.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(top: 8),
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey[300]!),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _wardSuggestions.length,
                    itemBuilder: (context, index) {
                      final location = _wardSuggestions[index];
                      return ListTile(
                        dense: true,
                        title: Text(location.name),
                        subtitle: Text(
                          '${location.constituency ?? ''}, ${location.county ?? ''}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: const Icon(
                          Icons.add_circle_outline,
                          size: 20,
                        ),
                        onTap: () => _addWard(location),
                      );
                    },
                  ),
                ),

              // Selected wards
              if (_selectedWards.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _selectedWards
                      .map(
                        (ward) => Chip(
                          label: Text(ward),
                          deleteIcon: const Icon(Icons.close, size: 18),
                          onDeleted: () => _removeWard(ward),
                          backgroundColor: Theme.of(
                            context,
                          ).primaryColor.withOpacity(0.1),
                        ),
                      )
                      .toList(),
                ),
              ],

              const SizedBox(height: 32),

              // Area Nicknames Section
              Row(
                children: [
                  const Icon(Icons.bookmark, size: 20, color: Colors.orange),
                  const SizedBox(width: 8),
                  Text(
                    'Area Nicknames (${_selectedNicknames.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Add common area names or nicknames (e.g., Ruaka, South B, Tena)',
                style: TextStyle(color: Colors.grey[600], fontSize: 13),
              ),
              const SizedBox(height: 12),

              // Nickname input
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _nicknameController,
                      decoration: InputDecoration(
                        hintText: 'Enter area nickname...',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        filled: true,
                        fillColor:
                            Theme.of(context).brightness == Brightness.dark
                            ? Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest
                                  .withOpacity(0.55)
                            : Colors.grey[100],
                      ),
                      onSubmitted: (_) => _addNickname(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _addNickname,
                    icon: const Icon(Icons.add),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.orange,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
              ),

              // Selected nicknames
              if (_selectedNicknames.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _selectedNicknames
                      .map(
                        (nickname) => Chip(
                          label: Text(nickname),
                          deleteIcon: const Icon(Icons.close, size: 18),
                          onDeleted: () => _removeNickname(nickname),
                          backgroundColor: Colors.orange.withOpacity(0.1),
                        ),
                      )
                      .toList(),
                ),
              ],

              const SizedBox(height: 32),

              // Save button
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _isLoading ? null : _save,
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _isLoading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: DwellyOrbitingLoader(),
                        )
                      : const Text(
                          'Save Preferences',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }
}
