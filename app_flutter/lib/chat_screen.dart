import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Chat Customer Service — memanggil Edge Function cs-chat
/// (LLM + fallback template, knowledge katalog, di sisi server).
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final ctrl = TextEditingController();
  final scroll = ScrollController();
  final List<_Msg> msgs = [];
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    msgs.add(_Msg(
        role: 'assistant',
        text: 'Halo! 👋 Aku CS Toko Barokah. Ada yang bisa dibantu? Tanya produk, harga, atau stok ya.'));
  }

  Future<void> _loadHistory() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString('cs_chat_history');
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw) as List;
        for (final m in list) {
          msgs.add(_Msg(
              role: m['role'] as String,
              text: (m['content'] ?? '') as String,
              source: (m['source'] ?? '') as String));
        }
        if (msgs.length > 1) setState(() {});
        _scrollDown();
      } catch (_) {}
    }
  }

  Future<void> _saveHistory() async {
    final sp = await SharedPreferences.getInstance();
    final trimmed = msgs.length > 30 ? msgs.sublist(msgs.length - 30) : msgs;
    await sp.setString('cs_chat_history',
        jsonEncode(trimmed.map((m) => m.toJson()).toList()));
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) {
        scroll.animateTo(scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  Future<void> send() async {
    final text = ctrl.text.trim();
    if (text.isEmpty || busy) return;
    ctrl.clear();
    setState(() {
      msgs.add(_Msg(role: 'user', text: text));
      busy = true;
    });
    _scrollDown();

    // history untuk LLM (tanpa pesan sambutan awal)
    final history = msgs.length > 1
        ? msgs.sublist(1, msgs.length - 1).map((m) => m.toJson()).toList()
        : <Map<String, dynamic>>[];

    String reply = '';
    String source = 'template';
    try {
      final r = await Supabase.instance.client.functions.invoke('cs-chat',
          body: {'message': text, 'history': history});
      final data = r.data;
      if (data is Map && data['ok'] == true) {
        reply = (data['reply'] ?? '') as String;
        source = (data['source'] ?? 'template') as String;
      }
    } catch (_) {}
    reply = reply.isEmpty
        ? 'Maaf, koneksi ke CS bermasalah. Coba lagi sebentar ya.'
        : reply;
    setState(() {
      msgs.add(_Msg(role: 'assistant', text: reply, source: source));
      busy = false;
    });
    _scrollDown();
    _saveHistory();
  }

  @override
  void dispose() {
    ctrl.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          CircleAvatar(
            radius: 16,
            backgroundColor: Colors.white,
            child: Icon(Icons.headset, size: 18, color: Colors.grey.shade800),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              Text('Customer Service', style: TextStyle(fontSize: 15)),
              Text('Toko Barokah • biasanya balas cepat',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w400)),
            ],
          ),
        ]),
        backgroundColor: const Color(0xFF059669),
        foregroundColor: Colors.white,
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView.builder(
              controller: scroll,
              padding: const EdgeInsets.all(12),
              itemCount: msgs.length + (busy ? 1 : 0),
              itemBuilder: (context, i) {
                if (i == msgs.length) {
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: const [
                        SizedBox(
                            height: 14,
                            width: 14,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                        SizedBox(width: 8),
                        Text('mengetik…',
                            style: TextStyle(color: Colors.grey, fontSize: 13)),
                      ]),
                    ),
                  );
                }
                final m = msgs[i];
                final mine = m.role == 'user';
                return Align(
                  alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    constraints: BoxConstraints(
                        maxWidth: MediaQuery.of(context).size.width * 0.78),
                    decoration: BoxDecoration(
                      color: mine ? const Color(0xFF059669) : Colors.grey.shade100,
                      borderRadius: BorderRadius.only(
                        topLeft: const Radius.circular(16),
                        topRight: const Radius.circular(16),
                        bottomLeft: mine
                            ? const Radius.circular(16)
                            : const Radius.circular(4),
                        bottomRight: mine
                            ? const Radius.circular(4)
                            : const Radius.circular(16),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(m.text,
                            style: TextStyle(
                                color: mine ? Colors.white : Colors.grey.shade900,
                                fontSize: 14)),
                        if (!mine &&
                            m.source == 'template' &&
                            m.text.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text('jawaban otomatis',
                                style: TextStyle(
                                    fontSize: 10, color: Colors.grey.shade500)),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          // Quick chips
          SizedBox(
            height: 42,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              children: ['Jam buka', 'Metode bayar', 'Bisa kirim?', 'Produk populer']
                  .map((c) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ActionChip(
                          label: Text(c, style: const TextStyle(fontSize: 12)),
                          onPressed: () {
                            ctrl.text = c;
                            send();
                          },
                        ),
                      ))
                  .toList(),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: ctrl,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => send(),
                    maxLength: 500,
                    decoration: InputDecoration(
                      hintText: 'Tulis pertanyaan…',
                      counterText: '',
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                CircleAvatar(
                  radius: 22,
                  backgroundColor: const Color(0xFF059669),
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.send, color: Colors.white, size: 20),
                    onPressed: busy ? null : send,
                  ),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}

class _Msg {
  final String role;
  final String text;
  final String source;
  _Msg({required this.role, required this.text, this.source = ''});

  Map<String, dynamic> toJson() =>
      {'role': role, 'content': text, if (source.isNotEmpty) 'source': source};
}


