// ─────────────────────────────────────────────────────────────
// table_talk_screen.dart  –  TableTalk real-time voice mixer
// ─────────────────────────────────────────────────────────────

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/models.dart';
import '../providers/group_provider.dart';
import '../theme.dart';
import '../services/table_talk_audio_service.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;
import 'package:vibration/vibration.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show Helper;

enum _VoiceGroup { foreground, background }

class _Participant {
  final String name;
  final Color color;
  double volume; // 0.0 – 1.5; updated proportionally when group slider moves
  bool muted;
  _VoiceGroup group;

  _Participant({
    required this.name,
    required this.color,
    this.volume = 1.0,
    this.muted = false,
    this.group = _VoiceGroup.background,
  });

  String get initials => name[0].toUpperCase();
}

// ─────────────────────────────────────────────────────────────
class TableTalkScreen extends StatefulWidget {
  final String groupName;
  final String venueName;
  final String? currentUsername;

  const TableTalkScreen({
    super.key,
    this.groupName = 'Your Group',
    this.venueName = 'Current Venue',
    this.currentUsername,
  });

  @override
  State<TableTalkScreen> createState() => _TableTalkScreenState();
}

class _TableTalkScreenState extends State<TableTalkScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final TableTalkAudioService _audioService = TableTalkAudioService();

  bool _isConnectedToAudio = false;
  bool _isConnectingToAudio = false;

  bool _selfMuted = false;
  bool _hasLeft = false;
  String? _username;
  IO.Socket? _socket;

  // The group whose TableTalk room the user is in (or about to join).
  // Each group gets its own LiveKit voice room and nudge room.
  Group? _selectedGroup;

  // The room the current audio session is connected to. Kept separate from
  // _selectedGroup so nudges still route to the right room mid-session.
  String? _connectedRoom;

  String _roomFor(Group group) => 'group-${group.id}';

  double _foregroundVolume = 1.0;
  double _backgroundVolume = 0.5;
  bool _foregroundMuted = false;
  bool _backgroundMuted = false;

  // Participants are no longer hardcoded.
  // This list gets filled with real LiveKit remote participants after joining.
  final List<_Participant> _participants = [];

  // Used to give each real participant a different avatar color.
  final List<Color> _participantColors = const [
    Color(0xFF3B82F6),
    Color(0xFF8B5CF6),
    Color(0xFF22C55E),
    Color(0xFFF97316),
    Color(0xFFEC4899),
    Color(0xFF14B8A6),
  ];

  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulseAnim;

@override
void initState() {
  super.initState();

  WidgetsBinding.instance.addObserver(this);

  _pulseCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  _pulseAnim = Tween<double>(begin: 0.5, end: 1.0).animate(
    CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
  );

  // Starts listening for nudge notifications from the backend.
  _setupNudgeSocket();
}

@override
void dispose() {
  WidgetsBinding.instance.removeObserver(this);

  // Remove the room listener before disconnecting so the screen
  // does not try to update after it has already been closed.
  _audioService.room?.removeListener(_roomListener);

  // Stop listening to nudge socket events when leaving this screen.
  _socket?.off('receive_nudge');
  _socket?.off('nudge_sent');
  _socket?.off('nudge_failed');
  _socket?.disconnect();

  _pulseCtrl.dispose();
  _audioService.disconnect();
  super.dispose();
}

@override
void didChangeAppLifecycleState(AppLifecycleState state) {
  if (state == AppLifecycleState.resumed && _isConnectedToAudio) {
    // Reassert speakerphone routing — Android can silently revert
    // this after the app is backgrounded and foregrounded again.
    Helper.setSpeakerphoneOn(true);
  }
}

void _setupNudgeSocket() {
  _socket = IO.io(
    'https://togetherirl.onrender.com',
    IO.OptionBuilder()
        .setTransports(['websocket'])
        .disableAutoConnect()
        .build(),
  );

  _socket!.connect();

  _socket!.onConnect((_) {
    debugPrint('Nudge socket connected');
  });

  _socket!.on('receive_nudge', (data) async {
    final hasVibrator = await Vibration.hasVibrator();

    if (hasVibrator == true) {
      Vibration.vibrate(duration: 300);
    }

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${data['fromUser']} wants to talk to you'),
      ),
    );
  });

  _socket!.on('nudge_sent', (data) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(data['message'] ?? 'Nudge sent.'),
      ),
    );
  });

  _socket!.on('nudge_failed', (data) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(data['message'] ?? 'Nudge failed.'),
      ),
    );
  });
}

Future<String?> _askForUsername() async {
  final controller = TextEditingController(text: _username ?? '');

  final name = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      title: const Text('Join TableTalk'),

      // Username input field
      content: TextField(
        controller: controller,
        autofocus: true,

        // Lets the enter key submit properly
        textInputAction: TextInputAction.done,

        decoration: const InputDecoration(
          labelText: 'Your name',
          hintText: 'Enter your name',
        ),

        // Handles pressing enter on the keyboard
        onSubmitted: (value) {
          final typedName = value.trim();

          if (typedName.isEmpty) return;

          Navigator.pop(context, typedName);
        },
      ),

      actions: [
        // Cancel button
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),

        // Join button
        ElevatedButton(
          onPressed: () {
            final typedName = controller.text.trim();

            if (typedName.isEmpty) return;

            Navigator.pop(context, typedName);
          },
          child: const Text('Join'),
        ),
      ],
    ),
  );

  return name;
}
  // ── Group helpers ────────────────────────────────────────────

  /// The current user's display name inside [group], taken from their profile.
  /// If another member shares the same name, a short suffix is added so the
  /// two people don't collide in the voice room (LiveKit identities must be
  /// unique per room). Returns null if the user isn't found in the group.
  String? _displayNameIn(Group group) {
    final myId = Supabase.instance.client.auth.currentUser?.id;
    if (myId == null) return null;

    GroupMember? me;
    for (final m in group.members) {
      if (m.userId == myId) me = m;
    }
    if (me == null) return null;

    final name = me.displayName.trim();
    if (name.isEmpty) return null;

    final duplicate = group.members
        .any((m) => m.userId != myId && m.displayName.trim() == name);
    return duplicate ? '$name #${myId.substring(0, 4)}' : name;
  }

  void _selectGroup(Group group) {
    if (_selectedGroup?.id == group.id) return;

    if (_isConnectedToAudio || _isConnectingToAudio) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Leave the current session before switching groups.'),
        ),
      );
      return;
    }

    setState(() {
      _selectedGroup = group;
      _hasLeft = false;
      _username = null;
    });
  }

  // ── Audio helpers ────────────────────────────────────────────
Future<void> _connectAudio() async {
  final group = _selectedGroup;
  if (group == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Pick a group to start TableTalk.')),
    );
    return;
  }

  final username = _displayNameIn(group) ?? await _askForUsername();

  if (username == null || username.trim().isEmpty) {
    return;
  }
  final roomName = _roomFor(group);

  setState(() {
    _username = username.trim();
    _isConnectingToAudio = true;
  });

  try {
    await _audioService.connect(
      username: _username!,
      roomName: roomName,
    );

    _connectedRoom = roomName;
    _socket?.emit('register', {
      'username': _username,
      'room': roomName,
    });

    _syncParticipantsFromLiveKit();

    _audioService.room?.addListener(_roomListener);

    setState(() {
      _isConnectedToAudio = true;
      _selfMuted = false;
      _hasLeft = false;
    });
  } catch (e) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Could not connect to TableTalk audio: $e'),
      ),
    );
  } finally {
    if (mounted) {
      setState(() {
        _isConnectingToAudio = false;
      });
    }
  }
}

  Future<void> _disconnectAudio() async {
    // Stop listening to LiveKit room updates before disconnecting.
    _audioService.room?.removeListener(_roomListener);

    await _audioService.disconnect();

    if (!mounted) return;

    setState(() {
      _isConnectedToAudio = false;
      _selfMuted = false;
      _participants.clear();
    });
  }

  Future<void> _toggleSelfMute() async {
    final newMutedValue = !_selfMuted;

    await _audioService.setMicEnabled(!newMutedValue);

    setState(() {
      _selfMuted = newMutedValue;
    });
  }

  // This runs whenever LiveKit says the room changed.
  // It keeps the UI participant list synced with the actual voice room.
  void _roomListener() {
  // Prevents updates after the widget has been disposed
    if (!mounted) return;

  // Refresh participant list from LiveKit
    _syncParticipantsFromLiveKit();
}

  void _syncParticipantsFromLiveKit() {
    if (!mounted) return;
    final liveKitNames = _audioService.getParticipantNames();

    setState(() {
      for (final name in liveKitNames) {
        final alreadyExists = _participants.any((p) => p.name == name);

        if (!alreadyExists) {
          final color =
              _participantColors[_participants.length % _participantColors.length];

          _participants.add(
            _Participant(
              name: name,
              color: color,
              volume: _backgroundVolume,
              group: _VoiceGroup.background,
            ),
          );
        }
      }

      // Remove people from the UI if they are no longer in the LiveKit room.
      _participants.removeWhere(
        (p) => !liveKitNames.contains(p.name),
      );
    });
  }

  // ── Mixer helpers ────────────────────────────────────────────
  void _toggleMute(int index) {
    setState(() {
      _participants[index].muted = !_participants[index].muted;
    });

    _audioService.setParticipantMuted(
      participantIdentity: _participants[index].name,
      muted: _participants[index].muted,
    );
  }

  void _setIndividualVolume(int index, double v) {
    setState(() {
      _participants[index].volume = v;
    });

    _audioService.setParticipantVolume(
      participantIdentity: _participants[index].name,
      volume: v,
    );
  }

  // When the group slider moves, scale all participants in that group proportionally
  // so their individual sliders react visually.
  void _setGroupVolume(bool isForeground, double newVol) {
    final oldVol = isForeground ? _foregroundVolume : _backgroundVolume;
    final targetGroup =
        isForeground ? _VoiceGroup.foreground : _VoiceGroup.background;

    setState(() {
      if (isForeground) {
        _foregroundVolume = newVol;
      } else {
        _backgroundVolume = newVol;
      }

      for (final p in _participants) {
        if (p.group != targetGroup) continue;

        if (oldVol < 0.001) {
          // Was at zero — restore individuals to the new group value
          p.volume = newVol.clamp(0.0, 1.5);
        } else {
          p.volume = (p.volume * newVol / oldVol).clamp(0.0, 1.5);
        }

        _audioService.setParticipantVolume(
          participantIdentity: p.name,
          volume: p.volume,
        );
      }
    });
  }

  void _toggleGroupMute(bool isForeground) {
    final targetGroup =
        isForeground ? _VoiceGroup.foreground : _VoiceGroup.background;

    setState(() {
      if (isForeground) {
        _foregroundMuted = !_foregroundMuted;
      } else {
        _backgroundMuted = !_backgroundMuted;
      }
    });

    final shouldMute = isForeground ? _foregroundMuted : _backgroundMuted;

    for (final p in _participants) {
      if (p.group != targetGroup) continue;

      _audioService.setParticipantMuted(
        participantIdentity: p.name,
        muted: shouldMute,
      );
    }
  }

  void _moveToForeground(int index) {
  setState(() {
    _participants[index].group = _VoiceGroup.foreground;
    _participants[index].volume = _foregroundVolume;
  });

  _audioService.setParticipantVolume(
    participantIdentity: _participants[index].name,
    volume: _foregroundMuted ? 0.0 : _foregroundVolume,
  );
}

void _moveToBackground(int index) {
  setState(() {
    _participants[index].group = _VoiceGroup.background;
    _participants[index].volume = _backgroundVolume;
  });

  _audioService.setParticipantVolume(
    participantIdentity: _participants[index].name,
    volume: _backgroundMuted ? 0.0 : _backgroundVolume,
  );
}

  List<MapEntry<int, _Participant>> get _foregroundList => _participants
      .asMap()
      .entries
      .where((e) => e.value.group == _VoiceGroup.foreground)
      .toList();

  List<MapEntry<int, _Participant>> get _backgroundList => _participants
      .asMap()
      .entries
      .where((e) => e.value.group == _VoiceGroup.background)
      .toList();

  // ── Build ────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final groups = context.watch<GroupProvider>().groups;

    // Keep the selection valid as groups load, get created, or are left.
    if (groups.isEmpty) {
      _selectedGroup = null;
    } else {
      final current = _selectedGroup;
      Group? refreshed;
      if (current != null) {
        for (final g in groups) {
          if (g.id == current.id) refreshed = g;
        }
      }
      // Only fall back to another group when not mid-session.
      if (refreshed != null) {
        _selectedGroup = refreshed;
      } else if (!_isConnectedToAudio && !_isConnectingToAudio) {
        _selectedGroup = groups.first;
      }
    }

    if (groups.isEmpty) return _buildNoGroupsState(context);
    if (_hasLeft) return _buildLeftState(context);
    return Scaffold(
      backgroundColor: Colors.white,
      body: Column(
        children: [
          _buildHeader(context),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  // ── No groups state ──────────────────────────────────────────
  Widget _buildNoGroupsState(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.headset_mic_outlined,
                  size: 56, color: AppTheme.mutedForeground),
              const SizedBox(height: 16),
              const Text(
                'No groups yet',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                'Create or join a group from Home to start a TableTalk session with them.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: AppTheme.mutedForeground),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Group selector pills ─────────────────────────────────────
  Widget _buildGroupPills(List<Group> groups) {
    final locked = _isConnectedToAudio || _isConnectingToAudio;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: groups.map((group) {
          final selected = _selectedGroup?.id == group.id;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: GestureDetector(
              onTap: () => _selectGroup(group),
              child: Opacity(
                opacity: locked && !selected ? 0.5 : 1.0,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: selected
                        ? Colors.white
                        : Colors.white.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(group.emoji, style: const TextStyle(fontSize: 14)),
                      const SizedBox(width: 6),
                      Text(
                        group.name,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: selected
                              ? const Color(0xFF4F46E5)
                              : Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  // ── Left state ───────────────────────────────────────────────
  Widget _buildLeftState(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Column(
        children: [
          _buildHeader(context, dimmed: true),
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.call_end,
                      size: 56, color: AppTheme.mutedForeground),
                  const SizedBox(height: 16),
                  const Text(
                    'You left the session',
                    style: TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Others are still connected.',
                    style: TextStyle(
                        fontSize: 14, color: AppTheme.mutedForeground),
                  ),
                  const SizedBox(height: 24),
                  ElevatedButton(
                    onPressed: _connectAudio,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 32, vertical: 14),
                    ),
                    child: const Text('Rejoin Session'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Header — session info chip only, no title bar ────────────
  Widget _buildHeader(BuildContext context, {bool dimmed = false}) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: dimmed
              ? [Colors.grey.shade400, Colors.grey.shade600]
              : const [Color(0xFF4F46E5), Color(0xFF7C3AED)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      padding: EdgeInsets.only(
        top: MediaQuery.of(context).padding.top + 12,
        left: 16,
        right: 16,
        bottom: 16,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Left: session info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _selectedGroup != null
                        ? '${_selectedGroup!.emoji} ${_selectedGroup!.name}'
                        : widget.groupName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _selectedGroup != null
                        ? '${_selectedGroup!.members.length} member${_selectedGroup!.members.length == 1 ? '' : 's'}'
                        : widget.venueName,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.8),
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (!dimmed && _isConnectedToAudio)
                        AnimatedBuilder(
                          animation: _pulseAnim,
                          builder: (_, __) => Opacity(
                            opacity: _pulseAnim.value,
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: const BoxDecoration(
                                color: Color(0xFF4ADE80),
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        )
                      else
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: dimmed || !_isConnectedToAudio
                                ? Colors.grey
                                : const Color(0xFF4ADE80),
                            shape: BoxShape.circle,
                          ),
                        ),
                      const SizedBox(width: 6),
                      Text(
                        dimmed
                            ? 'Disconnected'
                            : _isConnectingToAudio
                                ? 'Connecting...'
                                : _isConnectedToAudio
                                    ? 'Live · ${_participants.length + 1} connected'
                                    : 'Not connected',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // Right: mic + leave controls
            if (!dimmed) ...[
              const SizedBox(width: 12),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GestureDetector(
                    onTap: _isConnectedToAudio ? _toggleSelfMute : _connectAudio,
                    child: Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: _selfMuted
                            ? Colors.red.withValues(alpha: 0.35)
                            : Colors.white.withValues(alpha: 0.2),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _isConnectedToAudio
                            ? (_selfMuted ? Icons.mic_off : Icons.mic)
                            : Icons.mic_none,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  GestureDetector(
                    onTap: () => _confirmLeave(context),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Text(
                        _isConnectedToAudio ? 'Leave' : 'Join',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
          if (context.read<GroupProvider>().groups.length > 1) ...[
            const SizedBox(height: 12),
            _buildGroupPills(context.read<GroupProvider>().groups),
          ],
        ],
      ),
    );
  }

  // ── Body ─────────────────────────────────────────────────────
  Widget _buildBody() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
      children: [
        _buildGroupBox(isForeground: true),
        const SizedBox(height: 16),
        _buildGroupBox(isForeground: false),
      ],
    );
  }

  // ── Group box — header + slider + participant tiles inside ────
  Widget _buildGroupBox({required bool isForeground}) {
    final label = isForeground ? 'Foreground' : 'Background';
    final subtitle = isForeground
        ? 'People you want to hear clearly'
        : 'Others at the table — lower volume by default';
    final volume = isForeground ? _foregroundVolume : _backgroundVolume;
    final groupMuted = isForeground ? _foregroundMuted : _backgroundMuted;
    final participants = isForeground ? _foregroundList : _backgroundList;

    return Container(
      decoration: BoxDecoration(
        color: isForeground
            ? AppTheme.primary.withValues(alpha: 0.04)
            : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isForeground
              ? AppTheme.primary.withValues(alpha: 0.25)
              : AppTheme.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Group header ──────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF0F172A),
                            ),
                          ),
                          Text(
                            subtitle,
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.mutedForeground,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Group mute button
                    GestureDetector(
                      onTap: _isConnectedToAudio
                          ? () => _toggleGroupMute(isForeground)
                          : null,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: groupMuted
                              ? AppTheme.destructive.withValues(alpha: 0.1)
                              : const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              groupMuted
                                  ? Icons.volume_off
                                  : Icons.volume_up,
                              size: 14,
                              color: groupMuted
                                  ? AppTheme.destructive
                                  : AppTheme.mutedForeground,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              groupMuted ? 'Unmute' : 'Mute',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: groupMuted
                                    ? AppTheme.destructive
                                    : AppTheme.mutedForeground,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                // Group volume slider
                Row(
                  children: [
                    Expanded(
                      child: Slider(
                        value: groupMuted ? 0.0 : volume,
                        min: 0.0,
                        max: 1.5,
                        divisions: 30,
                        activeColor: AppTheme.primary,
                        onChanged: groupMuted || !_isConnectedToAudio
                            ? null
                            : (v) => _setGroupVolume(isForeground, v),
                      ),
                    ),
                    SizedBox(
                      width: 44,
                      child: Text(
                        groupMuted ? 'muted' : '${(volume * 100).round()}%',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: groupMuted
                              ? AppTheme.destructive
                              : const Color(0xFF0F172A),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ],
            ),
          ),

          // ── Participant tiles inside the box ──────────────────
          if (participants.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
              child: Text(
                isForeground
                    ? 'Tap "Foreground" on someone in the Background group'
                    : _isConnectedToAudio
                        ? 'Waiting for others to join...'
                        : 'Join audio to see people at the table',
                style: TextStyle(
                  fontSize: 13,
                  color: AppTheme.mutedForeground,
                  fontStyle: FontStyle.italic,
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: Column(
                children: participants
                    .map(
                      (e) => _ParticipantTile(
                        key: ValueKey(e.value.name),
                        participant: e.value,
                        onMuteToggle: () => _toggleMute(e.key),
                        onVolumeChanged: (v) =>
                            _setIndividualVolume(e.key, v),
                        onGroupToggle: isForeground
                            ? () => _moveToBackground(e.key)
                            : () => _moveToForeground(e.key),
                        onNudge: () => _sendNudge(e.value.name),
                        isInForeground: isForeground,
                        enabled: _isConnectedToAudio,
                      ),
                    )
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }

// ── Leave confirmation ───────────────────────────────────────
Future<void> _confirmLeave(BuildContext context) async {
  if (!_isConnectedToAudio) {
    await _connectAudio();
    return;
  }

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => AlertDialog(
      title: const Text('Leave session?'),
      content: const Text(
        'Others will stay connected. You can rejoin anytime.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, true),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.destructive,
            foregroundColor: Colors.white,
          ),
          child: const Text('Leave'),
        ),
      ],
    ),
  );

  if (confirmed == true && mounted) {
    await _disconnectAudio();
    setState(() => _hasLeft = true);
  }
}

void _sendNudge(String toUser) {
  if (_username == null) return;

  _socket?.emit('send_nudge', {
    'room': _connectedRoom ?? (_selectedGroup != null ? _roomFor(_selectedGroup!) : ''),
    'fromUser': _username,
    'toUser': toUser,
  });
}
    }

// ─────────────────────────────────────────────────────────────
// _ParticipantTile — collapsed by default; expands on chevron
// tap to reveal the individual fine-tune slider.
// ─────────────────────────────────────────────────────────────
class _ParticipantTile extends StatefulWidget {
  final _Participant participant;
  final VoidCallback onMuteToggle;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onGroupToggle;
  final VoidCallback onNudge;
  final bool isInForeground;
  final bool enabled;

  const _ParticipantTile({
    super.key,
    required this.participant,
    required this.onMuteToggle,
    required this.onVolumeChanged,
    required this.onGroupToggle,
    required this.onNudge,
    required this.isInForeground,
    required this.enabled,
  });

  @override
  State<_ParticipantTile> createState() => _ParticipantTileState();
}

class _ParticipantTileState extends State<_ParticipantTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.participant;
    final isMuted = p.muted;
    final pct = '${(p.volume * 100).round()}%';

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Opacity(
        opacity: widget.enabled ? 1.0 : 0.55,
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppTheme.border),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    // Avatar
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: isMuted
                            ? p.color.withValues(alpha: 0.35)
                            : p.color,
                        shape: BoxShape.circle,
                      ),
                      child: Center(
                        child: Text(
                          p.initials,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(width: 10),

                    Expanded(
                      child: Text(
                        p.name,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          color: isMuted
                              ? AppTheme.mutedForeground
                              : const Color(0xFF0F172A),
                        ),
                      ),
                    ),

                    // Group toggle
                    GestureDetector(
                      onTap: widget.enabled ? widget.onGroupToggle : null,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: widget.isInForeground
                              ? Colors.grey.shade100
                              : AppTheme.primary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              widget.isInForeground
                                  ? Icons.arrow_downward
                                  : Icons.arrow_upward,
                              size: 11,
                              color: widget.isInForeground
                                  ? AppTheme.mutedForeground
                                  : AppTheme.primary,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              widget.isInForeground
                                  ? 'Background'
                                  : 'Foreground',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: widget.isInForeground
                                    ? AppTheme.mutedForeground
                                    : AppTheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(width: 6),

                    // Nudge button
                    GestureDetector(
                      onTap: widget.enabled ? widget.onNudge : null,
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          Icons.notifications_active_outlined,
                          size: 16,
                          color: AppTheme.primary,
                        ),
                      ),
                    ),

                    const SizedBox(width: 6),

                    // Per-person mute
                    GestureDetector(
                      onTap: widget.enabled ? widget.onMuteToggle : null,
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: isMuted
                              ? AppTheme.destructive.withValues(alpha: 0.1)
                              : const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          isMuted ? Icons.volume_off : Icons.volume_up,
                          size: 16,
                          color: isMuted
                              ? AppTheme.destructive
                              : AppTheme.mutedForeground,
                        ),
                      ),
                    ),

                    const SizedBox(width: 6),

                    // Expand/collapse
                    GestureDetector(
                      onTap: () => setState(() => _expanded = !_expanded),
                      child: Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                        size: 20,
                        color: AppTheme.mutedForeground,
                      ),
                    ),
                  ],
                ),
              ),

              // Fine-tune slider
              if (_expanded)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Row(
                    children: [
                      Text(
                        'Fine-tune',
                        style: TextStyle(
                          fontSize: 11,
                          color: AppTheme.mutedForeground,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: isMuted ? 0.0 : p.volume,
                          min: 0.0,
                          max: 1.5,
                          divisions: 30,
                          activeColor: AppTheme.primary,
                          onChanged: isMuted || !widget.enabled
                              ? null
                              : widget.onVolumeChanged,
                        ),
                      ),
                      SizedBox(
                        width: 38,
                        child: Text(
                          isMuted ? 'muted' : pct,
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: isMuted
                                ? AppTheme.destructive
                                : const Color(0xFF0F172A),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}