import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../features/auth/presentation/forgot_password_screen.dart';
import '../../features/auth/presentation/email_verification_screen.dart';
import '../errors/ui_error.dart';
import '../errors/app_error.dart';
import '../models/user.dart';
import '../services/auth_service.dart';
import 'package:realestate/core/widgets/dwelly_orbiting_loader.dart';

bool _isAuthSheetOpen = false;

Future<void> showLoginBottomSheet(
  BuildContext context, {
  required VoidCallback onSuccess,
}) {
  if (_isAuthSheetOpen) {
    return Future.value();
  }
  _isAuthSheetOpen = true;

  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetContext) => SharedLoginForm(
      onSuccess: () {
        if (Navigator.of(sheetContext).canPop()) {
          Navigator.of(sheetContext).pop();
        }
        onSuccess();
      },
    ),
  ).whenComplete(() => _isAuthSheetOpen = false);
}

Future<void> showSignupBottomSheet(
  BuildContext context, {
  required VoidCallback onSuccess,
}) {
  if (_isAuthSheetOpen) {
    return Future.value();
  }
  _isAuthSheetOpen = true;

  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetContext) => SharedSignupForm(
      onSuccess: () {
        if (Navigator.of(sheetContext).canPop()) {
          Navigator.of(sheetContext).pop();
        }
        onSuccess();
      },
    ),
  ).whenComplete(() => _isAuthSheetOpen = false);
}

class SharedLoginForm extends StatefulWidget {
  final VoidCallback onSuccess;

  const SharedLoginForm({super.key, required this.onSuccess});

  @override
  State<SharedLoginForm> createState() => _SharedLoginFormState();
}

class _SharedLoginFormState extends State<SharedLoginForm> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _mfaCodeController = TextEditingController();
  final _passwordFocusNode = FocusNode();
  bool _isLoading = false;
  bool _isGoogleLoading = false;
  bool _isRealAdminLoading = false;
  bool _isBluvberryLoading = false;
  bool _isMfaLoading = false;
  String? _error;
  MfaChallenge? _mfaChallenge;
  String _selectedMfaMethod = 'TOTP';

  @override
  void initState() {
    super.initState();
    _checkDeviceRecordedPasskey();
  }

  Future<void> _checkDeviceRecordedPasskey() async {
    final recordedEmail = await AuthService.getDeviceRecordedPasskeyEmail();
    if (mounted && recordedEmail != null && recordedEmail.isNotEmpty) {
      if (_emailController.text.trim().isEmpty) {
        setState(() {
          _emailController.text = recordedEmail;
        });
      }
    }
  }

  bool _requiresAccountChoice(AuthResponse authResponse) {
    final role = authResponse.role.toUpperCase();
    return role == 'ADMIN' || role == 'SUPER_ADMIN';
  }

  void _resetToPrimaryLogin() {
    _mfaCodeController.clear();
    _passwordController.clear();
    setState(() {
      _mfaChallenge = null;
      _selectedMfaMethod = 'TOTP';
      _error = null;
    });
  }

  Future<bool?> _showAdminAccountChoice(AuthResponse authResponse) async {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Admin account detected'),
        content: Text(
          '${authResponse.email} is an admin account. '
          'Do you want to use this same account in the Flutter app, or sign in with a different account instead?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Use Different Account'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Continue as Admin'),
          ),
        ],
      ),
    );
  }

  Future<void> _completeAuthenticatedLogin(AuthResponse authResponse) async {
    if (_requiresAccountChoice(authResponse)) {
      final continueAsAdmin = await _showAdminAccountChoice(authResponse);
      if (continueAsAdmin != true) {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _isGoogleLoading = false;
            _isRealAdminLoading = false;
            _isBluvberryLoading = false;
            _isMfaLoading = false;
            _error = null;
          });
        }
        return;
      }
    }

    await AuthService.persistAuthResponse(authResponse);
    if (!mounted) return;
    widget.onSuccess();
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _mfaCodeController.dispose();
    _passwordFocusNode.dispose();
    super.dispose();
  }

  Future<void> _handleConcurrentLogin(
    Future<void> Function() retryAction,
  ) async {
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Account currently active'),
        content: const Text(
          'This account is already logged in on another device or session. '
          'Continuing will disconnect the other session. Do you want to continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );

    if (proceed == true) {
      await retryAction();
    } else if (mounted) {
      setState(() {
        _isLoading = false;
        _isGoogleLoading = false;
        _isRealAdminLoading = false;
        _isBluvberryLoading = false;
      });
    }
  }

  Future<void> _login({bool forceLogin = false}) async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final result = await AuthService.loginInit(
        _emailController.text.trim(),
        _passwordController.text,
        persistAuthenticatedSession: false,
        forceLogin: forceLogin,
      );

      if (result.status == LoginInitStatus.authenticated) {
        if (result.authResponse == null) {
          throw Exception('Login response is missing authentication details');
        }
        await _completeAuthenticatedLogin(result.authResponse!);
        return;
      }

      if (result.challenge == null) {
        throw Exception('MFA challenge is missing');
      }

      setState(() {
        _mfaChallenge = result.challenge;
        final methods = result.challenge!.availableMethods
            .where((m) => m != 'PUSH')
            .toList();
        _selectedMfaMethod =
            (result.challenge!.preferredMethod != 'PUSH'
                ? result.challenge!.preferredMethod
                : null) ??
            (methods.isNotEmpty ? methods.first : 'TOTP');
      });
    } catch (e) {
      if (!mounted) return;
      if (e is AppError && e.code == AppErrorCode.concurrentLogin) {
        await _handleConcurrentLogin(() => _login(forceLogin: true));
        return;
      }
      if (isSilentError(e)) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallbackMessage: 'Login failed. Please try again.',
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

  Future<void> _googleLogin({bool forceLogin = false}) async {
    setState(() {
      _isGoogleLoading = true;
      _error = null;
    });

    try {
      final authResponse = await AuthService.googleLogin(
        persistSession: false,
        forceLogin: forceLogin,
      );
      await _completeAuthenticatedLogin(authResponse);
    } catch (e) {
      if (!mounted) return;
      if (e is AppError && e.code == AppErrorCode.concurrentLogin) {
        await _handleConcurrentLogin(() => _googleLogin(forceLogin: true));
        return;
      }
      if (isSilentError(e)) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallbackMessage: 'Google sign-in failed. Please try again.',
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _isGoogleLoading = false;
        });
      }
    }
  }

  Future<void> _realAdminLogin() async {
    setState(() {
      _isRealAdminLoading = true;
      _error = null;
    });

    try {
      final authResponse = await AuthService.realAdminSsoLogin(
        persistSession: false,
      );
      await _completeAuthenticatedLogin(authResponse);
    } catch (e) {
      if (!mounted || isSilentError(e)) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallbackMessage: 'RealAdmin sign-in failed. Please try again.',
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _isRealAdminLoading = false;
        });
      }
    }
  }

  Future<void> _bluvberryLogin() async {
    setState(() {
      _isBluvberryLoading = true;
      _error = null;
    });

    try {
      final authResponse = await AuthService.bluvberryLogin(
        persistSession: false,
      );
      await _completeAuthenticatedLogin(authResponse);
    } catch (e) {
      if (!mounted || isSilentError(e)) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallbackMessage: 'Bluvberry sign-in failed. Please try again.',
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _isBluvberryLoading = false;
        });
      }
    }
  }

  Future<void> _startPasskeyWithEmailPrompt({bool forceLogin = false}) async {
    String? email = _emailController.text.trim();
    if (email.isEmpty) {
      email = await AuthService.getDeviceRecordedPasskeyEmail();
    }
    if (email == null || email.isEmpty) {
      email = await _showPasskeyEmailPrompt();
    }
    if (!mounted || email == null || email.isEmpty) return;

    setState(() {
      _isMfaLoading = true;
      _error = null;
      _emailController.text = email!;
    });

    try {
      final authResponse = await AuthService.loginWithPasskey(
        email,
        persistSession: false,
        forceLogin: forceLogin,
      );
      await _completeAuthenticatedLogin(authResponse);
    } catch (e) {
      if (!mounted) return;
      if (e is AppError && e.code == AppErrorCode.concurrentLogin) {
        await _handleConcurrentLogin(
          () => _startPasskeyWithEmailPrompt(forceLogin: true),
        );
        return;
      }
      final noCredential = AuthService.isPasskeyNoCredentialError(e);
      final differentAccount = AuthService.isPasskeyDifferentAccountError(e);
      final message = userErrorMessage(
        e,
        fallbackMessage: 'Passkey sign-in failed. Please try again.',
      );

      if (noCredential || differentAccount) {
        final fallbackMessage = differentAccount
            ? 'A passkey is available on this device, but it belongs to a different account email.\nUse password sign-in, then register passkey for this email.'
            : 'No passkey found for this email on this device.\nUse password sign-in, then register passkey again on this phone.';
        final title = differentAccount
            ? 'Passkey belongs to another account'
            : 'No passkey found on this device';
        final usePassword = await _showPasskeyNoCredentialFallback(
          email,
          title,
          fallbackMessage,
        );
        if (!mounted) return;

        setState(() {
          _error = fallbackMessage;
        });

        if (usePassword == true) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            FocusScope.of(context).requestFocus(_passwordFocusNode);
          });
        }
      } else {
        if (isSilentError(e)) return;
        setState(() {
          _error = message;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isMfaLoading = false;
        });
      }
    }
  }

  Future<String?> _showPasskeyEmailPrompt() async {
    return showDialog<String>(
      context: context,
      builder: (_) =>
          _PasskeyEmailPromptDialog(initialEmail: _emailController.text.trim()),
    );
  }

  Future<bool?> _showPasskeyNoCredentialFallback(
    String email,
    String title,
    String helperMessage,
  ) async {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(email, style: TextStyle(color: Colors.grey[700])),
            const SizedBox(height: 8),
            Text(helperMessage),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Use Password Instead'),
          ),
        ],
      ),
    );
  }

  Future<void> _verifyMfa() async {
    if (_mfaChallenge == null) return;
    if (_selectedMfaMethod != 'PASSKEY' &&
        _mfaCodeController.text.trim().isEmpty) {
      setState(() => _error = 'Please enter your verification code');
      return;
    }

    setState(() {
      _isMfaLoading = true;
      _error = null;
    });

    try {
      late final AuthResponse authResponse;
      switch (_selectedMfaMethod) {
        case 'TOTP':
          authResponse = await AuthService.verifyTotpLogin(
            challengeId: _mfaChallenge!.challengeId,
            challengeToken: _mfaChallenge!.challengeToken,
            code: _mfaCodeController.text.trim(),
            persistSession: false,
          );
          break;
        case 'RECOVERY':
          authResponse = await AuthService.verifyRecoveryLogin(
            challengeId: _mfaChallenge!.challengeId,
            challengeToken: _mfaChallenge!.challengeToken,
            recoveryCode: _mfaCodeController.text.trim(),
            persistSession: false,
          );
          break;
        case 'PASSKEY':
          authResponse = await AuthService.completePasskeyChallenge(
            challengeId: _mfaChallenge!.challengeId,
            challengeToken: _mfaChallenge!.challengeToken,
            persistSession: false,
          );
          break;
        default:
          throw Exception('Unsupported MFA method');
      }

      await _completeAuthenticatedLogin(authResponse);
      return;
    } catch (e) {
      if (!mounted || isSilentError(e)) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallbackMessage: 'Verification failed. Please try again.',
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _isMfaLoading = false;
        });
      }
    }
  }

  String _mfaLabel(String method) {
    switch (method) {
      case 'PASSKEY':
        return 'Passkey';
      case 'RECOVERY':
        return 'Recovery Code';
      case 'TOTP':
      default:
        return 'Authenticator Code';
    }
  }

  @override
  Widget build(BuildContext context) {
    final requiresMfa = _mfaChallenge != null;
    final maxSheetHeight = MediaQuery.of(context).size.height * 0.95;

    return AnimatedPadding(
      duration: const Duration(milliseconds: 150),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxSheetHeight),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            MediaQuery.paddingOf(context).bottom + 24,
          ),
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
                    'Sign In',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 24),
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
                  TextFormField(
                    controller: _emailController,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: 'Email',
                      prefixIcon: const Icon(Icons.email),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Please enter your email';
                      }
                      if (!value.contains('@')) {
                        return 'Please enter a valid email';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _passwordController,
                    focusNode: _passwordFocusNode,
                    obscureText: true,
                    enabled: !requiresMfa,
                    decoration: InputDecoration(
                      labelText: 'Password',
                      prefixIcon: const Icon(Icons.lock),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Please enter your password';
                      }
                      return null;
                    },
                  ),
                  if (!requiresMfa)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed:
                            (_isLoading || _isGoogleLoading || _isMfaLoading)
                            ? null
                            : () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => ForgotPasswordScreen(
                                      initialEmail: _emailController.text
                                          .trim(),
                                    ),
                                  ),
                                );
                              },
                        child: const Text('Forgot password?'),
                      ),
                    ),
                  if (requiresMfa) ...[
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      initialValue: _selectedMfaMethod,
                      decoration: InputDecoration(
                        labelText: 'Verification Method',
                        prefixIcon: const Icon(Icons.verified_user_outlined),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      items: _mfaChallenge!.availableMethods
                          .where((method) => method != 'PUSH')
                          .map(
                            (method) => DropdownMenuItem(
                              value: method,
                              child: Text(_mfaLabel(method)),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setState(() {
                          _selectedMfaMethod = value;
                          _mfaCodeController.clear();
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                    if (_selectedMfaMethod != 'PASSKEY')
                      TextFormField(
                        controller: _mfaCodeController,
                        decoration: InputDecoration(
                          labelText: _selectedMfaMethod == 'RECOVERY'
                              ? 'Recovery Code'
                              : 'Authenticator Code',
                          prefixIcon: const Icon(Icons.password),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      )
                    else
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.blueGrey.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Text(
                          'Use your device passkey prompt to verify this sign in.',
                        ),
                      ),
                  ],
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: (_isLoading || _isMfaLoading)
                          ? null
                          : requiresMfa
                          ? _verifyMfa
                          : _login,
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: (_isLoading || _isMfaLoading)
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: DwellyOrbitingLoader(),
                            )
                          : Text(
                              requiresMfa ? 'Verify & Sign In' : 'Sign In',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                  ),
                  if (!requiresMfa) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        const Expanded(child: Divider()),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Text(
                            'OR',
                            style: TextStyle(
                              color: Colors.grey[600],
                              fontSize: 12,
                            ),
                          ),
                        ),
                        const Expanded(child: Divider()),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _SocialIconButton(
                          icon: Image.network(
                            'https://www.gstatic.com/firebasejs/ui/2.0.0/images/auth/google.svg',
                            height: 32,
                            width: 32,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                const Icon(Icons.g_mobiledata, size: 32),
                          ),
                          label: 'Google',
                          onPressed:
                              (_isLoading ||
                                  _isGoogleLoading ||
                                  _isBluvberryLoading ||
                                  _isMfaLoading)
                              ? null
                              : _googleLogin,
                          isLoading: _isGoogleLoading,
                        ),
                        _SocialIconButton(
                          icon: Image.asset(
                            'assets/images/WhatsApp Image 2026-05-30 at 18.05.36.jpeg',
                            height: 32,
                            width: 32,
                            fit: BoxFit.cover,
                          ),
                          label: 'RealAdmin',
                          onPressed:
                              (_isLoading ||
                                  _isGoogleLoading ||
                                  _isRealAdminLoading ||
                                  _isMfaLoading)
                              ? null
                              : _realAdminLogin,
                          isLoading: _isRealAdminLoading,
                        ),
                        _SocialIconButton(
                          icon: const Icon(Icons.key_outlined, size: 28),
                          label: 'Passkey',
                          onPressed:
                              (_isLoading ||
                                  _isGoogleLoading ||
                                  _isBluvberryLoading ||
                                  _isMfaLoading)
                              ? null
                              : _startPasskeyWithEmailPrompt,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Center(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            "Don't have an account?",
                            style: TextStyle(color: Colors.grey[600]),
                          ),
                          TextButton(
                            onPressed: () {
                              Navigator.pop(context);
                              showSignupBottomSheet(
                                context,
                                onSuccess: widget.onSuccess,
                              );
                            },
                            child: const Text(
                              'Sign Up',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PasskeyEmailPromptDialog extends StatefulWidget {
  final String initialEmail;

  const _PasskeyEmailPromptDialog({required this.initialEmail});

  @override
  State<_PasskeyEmailPromptDialog> createState() =>
      _PasskeyEmailPromptDialogState();
}

class _PasskeyEmailPromptDialogState extends State<_PasskeyEmailPromptDialog> {
  late final TextEditingController _controller;
  String? _inputError;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialEmail);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _continue() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _inputError = 'Email is required');
      return;
    }
    if (!trimmed.contains('@')) {
      setState(() => _inputError = 'Enter a valid email');
      return;
    }
    if (mounted) {
      Navigator.of(context).pop(trimmed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Continue with Passkey'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.emailAddress,
        onChanged: (_) {
          if (_inputError != null) {
            setState(() => _inputError = null);
          }
        },
        decoration: InputDecoration(
          labelText: 'Email',
          border: const OutlineInputBorder(),
          errorText: _inputError,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(onPressed: _continue, child: const Text('Continue')),
      ],
    );
  }
}

class SharedSignupForm extends StatefulWidget {
  final VoidCallback onSuccess;

  const SharedSignupForm({super.key, required this.onSuccess});

  @override
  State<SharedSignupForm> createState() => _SharedSignupFormState();
}

class _SharedSignupFormState extends State<SharedSignupForm> {
  final _formKey = GlobalKey<FormState>();
  final _firstNameController = TextEditingController();
  final _lastNameController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _isLoading = false;
  bool _isGoogleLoading = false;
  String? _error;
  bool _isDisposableEmail(String email) {
    final trimmed = email.trim().toLowerCase();
    final atIndex = trimmed.indexOf('@');
    if (atIndex < 1 || atIndex == trimmed.length - 1) return false;
    final domain = trimmed.substring(atIndex + 1);

    const disposableDomains = {
      'tempmail.com', 'temp-mail.org', 'temp-mail.io', 'tempmail.net', 'tempmailo.com',
      '10minutemail.com', '10minutemail.net', '10minutemail.org', '10minmail.com',
      'guerrillamail.com', 'guerrillamail.net', 'guerrillamail.org', 'guerrillamail.biz', 'guerrillamailblock.com', 'grr.la',
      'mailinator.com', 'mailinator2.com', 'sogetthis.com', 'suremail.info', 'mailinater.com',
      'yopmail.com', 'yopmail.fr', 'yopmail.net', 'cool.fr.nf', 'jetable.fr.nf', 'nospam.ze.tc',
      'trashmail.com', 'trashmail.net', 'trashmail.me', 'trashmail.org', 'trashcanmail.com',
      'getnada.com', 'abox.online', 'wuzup.net', 'givmail.com', 'dropmail.me',
      'dispostable.com', 'sharklasers.com', 'spam4.me', 'throwawaymail.com',
      'fakeinbox.com', 'crazymailing.com', 'maildrop.cc', 'mohmal.com',
      'disposablemail.com', 'tempmail.oess.net', 'emailondeck.com', 'mytemp.email',
      'boun.cr', 'inboxalias.com', 'anonbox.net', 'tmpmail.org', 'tmpmail.net',
      'disposable.email', '0clickemail.com', 'byom.de', 'dayrep.com', 'teleworm.us',
      'rhyta.com', 'einrot.com', 'armyspy.com', 'cuvox.de', 'superrito.com',
      'fleckens.hu', 'gustr.com', 'jourrapide.com', 'iinet.net.au', 'tempail.com',
      'fake-box.com', 'generator.email', 'incognitomail.org', 'burnermail.io',
      'trashmail.de', 'spambox.us', 'safetymail.info', 'mytempmail.com',
      'mailcatch.com', 'guerrillamail.info', 'sharklasers.org', 'yopmail.org',
      'tempmail.dev', 'tempmail.app', 'tempmail.plus', 'vmail.dev', 'disposable.com'
    };

    if (disposableDomains.contains(domain)) return true;

    for (final d in disposableDomains) {
      if (domain.endsWith('.$d')) return true;
    }

    const keywords = [
      'tempmail', 'disposable', 'throwaway', 'fakeinbox', 'mailinator',
      'trashmail', 'guerrillamail', '10minute', 'maildrop', 'yopmail',
      'getnada', 'anonbox', '0click', 'burnermail', 'incognitomail',
      'spambox', 'tempail', 'generator.email', 'receive-sms', 'fake-mail'
    ];

    for (final k in keywords) {
      if (domain.contains(k)) return true;
    }

    return false;
  }

  @override
  void dispose() {
    _firstNameController.dispose();
    _lastNameController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _googleLogin() async {
    setState(() {
      _isGoogleLoading = true;
      _error = null;
    });

    try {
      await AuthService.googleLogin();
      widget.onSuccess();
    } catch (e) {
      if (!mounted || isSilentError(e)) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallbackMessage: 'Google sign-in failed. Please try again.',
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _isGoogleLoading = false;
        });
      }
    }
  }

  Future<void> _signup() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final authResponse = await AuthService.register(
        email: _emailController.text.trim(),
        password: _passwordController.text,
        firstName: _firstNameController.text.trim(),
        lastName: _lastNameController.text.trim(),
        phone: _phoneController.text.trim().isEmpty
            ? null
            : _phoneController.text.trim(),
        persistSession: false,
      );

      if (!mounted) return;

      await Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute(
          builder: (_) => EmailVerificationScreen(
            email: _emailController.text.trim(),
            onVerified: () async {
              await AuthService.persistAuthResponse(authResponse);
              widget.onSuccess();
            },
          ),
        ),
      );
    } catch (e) {
      if (!mounted || isSilentError(e)) return;
      setState(() {
        _error = userErrorMessage(
          e,
          fallbackMessage: 'Signup failed. Please try again.',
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

  void _launchLegalUrl(String url) {
    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  void _showSafetyPolicyDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.shield_outlined, color: Colors.blue),
            SizedBox(width: 8),
            Expanded(child: Text('Safety & Data Handling Policy')),
          ],
        ),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '• Data Encryption: All personal data and search queries are securely encrypted at rest and in transit.\n'
                '• Privacy Guarantee: Your personal identity and contact details are never publicly exposed or sold to advertisers.\n'
                '• Data Deletion Schedule: Lost & Found ID records and alert watchlists are automatically deleted from our servers after 7 days or upon match confirmation.\n'
                '• Safety & Security Advice: When arranging meetups for rentals, services, or found items, always meet in busy public places and exercise caution.',
                style: TextStyle(fontSize: 13, height: 1.5),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Got it'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxSheetHeight = MediaQuery.of(context).size.height * 0.95;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 150),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxSheetHeight),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            MediaQuery.paddingOf(context).bottom + 24,
          ),
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              ),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
                    'Create Account',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 24),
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
                    controller: _emailController,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: 'Email',
                      prefixIcon: const Icon(Icons.email),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return 'Please enter your email';
                      }
                      if (!value.contains('@')) {
                        return 'Please enter a valid email';
                      }
                      if (_isDisposableEmail(value)) {
                        return 'Disposable/temporary email addresses are not allowed';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _phoneController,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: 'Phone (optional)',
                      prefixIcon: const Icon(Icons.phone),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _passwordController,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: 'Password',
                      prefixIcon: const Icon(Icons.lock),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Please enter a password';
                      }
                      if (value.length < 6) {
                        return 'Password must be at least 6 characters';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _confirmPasswordController,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: 'Confirm Password',
                      prefixIcon: const Icon(Icons.lock_outline),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    validator: (value) {
                      if (value != _passwordController.text) {
                        return 'Passwords do not match';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _signup,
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
                              'Create Account',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Expanded(child: Divider()),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          'OR',
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const Expanded(child: Divider()),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _SocialIconButton(
                        icon: Image.network(
                          'https://www.gstatic.com/firebasejs/ui/2.0.0/images/auth/google.svg',
                          height: 32,
                          width: 32,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              const Icon(Icons.g_mobiledata, size: 32),
                        ),
                        label: 'Google',
                        onPressed: (_isLoading || _isGoogleLoading)
                            ? null
                            : _googleLogin,
                        isLoading: _isGoogleLoading,
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'By creating an account, you agree to our ',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey[600],
                        ),
                      ),
                      GestureDetector(
                        onTap: () => _launchLegalUrl(
                          'https://www.ishinadwelly.com/terms-and-conditions',
                        ),
                        child: Text(
                          'Terms of Service',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Theme.of(context).primaryColor,
                            fontWeight: FontWeight.w600,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                      Text(
                        ', ',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey[600],
                        ),
                      ),
                      GestureDetector(
                        onTap: () => _launchLegalUrl(
                          'https://www.ishinadwelly.com/privacy-policy',
                        ),
                        child: Text(
                          'Privacy Policy',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Theme.of(context).primaryColor,
                            fontWeight: FontWeight.w600,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                      Text(
                        ', and ',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey[600],
                        ),
                      ),
                      GestureDetector(
                        onTap: () => _showSafetyPolicyDialog(context),
                        child: Text(
                          'Safety Policy',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Theme.of(context).primaryColor,
                            fontWeight: FontWeight.w600,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                      Text(
                        '.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey[600],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Center(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          "Already have an account?",
                          style: TextStyle(color: Colors.grey[600]),
                        ),
                        TextButton(
                          onPressed: () {
                            Navigator.pop(context);
                            showLoginBottomSheet(
                              context,
                              onSuccess: widget.onSuccess,
                            );
                          },
                          child: const Text(
                            'Sign In',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SocialIconButton extends StatelessWidget {
  final Widget icon;
  final String label;
  final VoidCallback? onPressed;
  final bool isLoading;

  const _SocialIconButton({
    required this.icon,
    required this.label,
    this.onPressed,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(30),
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: Colors.grey[300]!),
            ),
            child: Center(
              child: isLoading
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: DwellyOrbitingLoader(),
                    )
                  : ClipOval(child: icon),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: Colors.grey[700],
          ),
        ),
      ],
    );
  }
}
