import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'monitor_screen.dart';
import 'viewer_screen.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  Future<void> _goMonitor(BuildContext context) async {
    await [Permission.camera, Permission.microphone].request();

    final camOk = await Permission.camera.isGranted;
    final micOk = await Permission.microphone.isGranted;

    if (!context.mounted) return;
    if (!camOk || !micOk) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
              'Camera and microphone permissions are required for Monitor mode'),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );
      return;
    }

    Navigator.push(
        context, MaterialPageRoute(builder: (_) => const MonitorScreen()));
  }

  void _goViewer(BuildContext context) {
    Navigator.push(
        context, MaterialPageRoute(builder: (_) => const ViewerScreen()));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 20),

              // Logo / Header
              Center(
                child: Column(
                  children: [
                    Container(
                      width: 90,
                      height: 90,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFF4D8EF5), Color(0xFF7FBDFF)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(24),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF4D8EF5).withValues(alpha: 0.4),
                            blurRadius: 20,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.baby_changing_station,
                        size: 48,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Baby Monitor',
                      style: TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'No server needed â€” phone to phone',
                      style: TextStyle(
                        fontSize: 15,
                        color: Color(0xFF6B96C8),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 48),

              // How it works
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D1D35),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFF1B3456)),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.info_outline,
                            size: 15, color: Color(0xFF4D8EF5)),
                        SizedBox(width: 6),
                        Text(
                          'How it works',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 10),
                    _Step(
                      n: '1',
                      text:
                          'Open the app on the baby\'s room phone â†’ tap Monitor',
                    ),
                    _Step(
                      n: '2',
                      text:
                          'The monitor phone shows its IP address',
                    ),
                    _Step(
                      n: '3',
                      text:
                          'Open the app on your phone â†’ tap Viewer â†’ enter the IP',
                    ),
                    _Step(
                      n: '4',
                      text:
                          'Both phones must be on the same WiFi (or use a hotspot)',
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 32),

              const Text(
                'Choose your role',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF6B96C8),
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(height: 16),

              _ModeCard(
                icon: Icons.videocam_rounded,
                title: 'Monitor',
                subtitle: "Place this phone in the baby's room",
                gradient: const [Color(0xFF4D8EF5), Color(0xFF65A5F7)],
                onTap: () => _goMonitor(context),
              ),

              const SizedBox(height: 14),

              _ModeCard(
                icon: Icons.personal_video_rounded,
                title: 'Viewer',
                subtitle: 'Watch and listen from your phone',
                gradient: const [Color(0xFF0088FF), Color(0xFF00C8FF)],
                onTap: () => _goViewer(context),
              ),

              const SizedBox(height: 30),
            ],
          ),
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final String n;
  final String text;

  const _Step({required this.n, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 18,
            height: 18,
            margin: const EdgeInsets.only(top: 1, right: 8),
            decoration: const BoxDecoration(
              color: Color(0xFF4D8EF5),
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(n,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.bold)),
            ),
          ),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    color: Color(0xFF6B96C8), fontSize: 12, height: 1.4)),
          ),
        ],
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final List<Color> gradient;
  final VoidCallback onTap;

  const _ModeCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.gradient,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors:
                gradient.map((c) => c.withValues(alpha: 0.15)).toList(),
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: gradient.first.withValues(alpha: 0.4),
            width: 1.5,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: gradient),
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: gradient.first.withValues(alpha: 0.4),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(icon, color: Colors.white, size: 28),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Colors.white),
                  ),
                  const SizedBox(height: 4),
                  Text(subtitle,
                      style: const TextStyle(
                          fontSize: 13, color: Color(0xFF6B96C8))),
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: gradient.first),
          ],
        ),
      ),
    );
  }
}
