// Supabase project credentials.
// The anon key is safe to include in client code — it's the public key.
// Never put the service role key here.
class AppConfig {
  static const supabaseUrl = 'https://fnroykdoqjbnripyatum.supabase.co';
  static const supabaseAnonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImZucm95a2RvcWpibnJpcHlhdHVtIiwicm9sZSI6ImFub24iLCJpYXQiOjE3Nzg0NjkyNDIsImV4cCI6MjA5NDA0NTI0Mn0.YjRWt6rkBkF9glJ6AWJ8FoPtKoNJXcxqDNwimUe0io8';

  // Base URL for the Dart backend server.
  //
  // Defaults to 10.0.2.2, the Android emulator's alias for the host machine.
  // Override it at build time for anything else, without editing this file:
  //   flutter run -d chrome --dart-define=API_BASE_URL=http://localhost:3000
  //   flutter run --dart-define=API_BASE_URL=http://192.168.1.41:3000   (phone on the LAN)
  //   flutter run --dart-define=API_BASE_URL=https://<your-service>.onrender.com
  static const apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:3000',
  );
}
