# Raspberry Pi のシステム状態を確認する監視スクリプト
# CPU温度・ディスク・メモリ・Swapを取得し、状態判定後にレポートへ保存

require "csv"
puts "=== Raspberry Pi System Check ==="

if ARGV.include?("--help") || ARGV.include?("-h")
  puts "使い方: ruby system_check.rb[表示件数]"
  puts
  puts "表示件数には1以上の整数を指定できます。省略時は5件です"
  puts
  puts "例:"
  puts " ruby system_check.rb # 履歴を5件表示"
  puts " ruby system_check.rb 3 # 履歴を3件表示"
  puts " ruby system_check.rb --help"
  exit 0
end

history_limit_text = ARGV.fetch(0, "5")

unless history_limit_text.match?(/\A[1-9][0-9]*\z/)
  warn "履歴表示件数は1以上の整数で指定してください。例: ruby system_check.rb 3"
  exit 1
end

history_limit = history_limit_text.to_i

# --- Basic system information ---

# ホスト名・実行ユーザー・稼働時間をLinuxコマンドから取得
puts "\n--- Hostname ---"
system("hostname")

puts "\n--- User ---" 
system("whoami")

puts "\n--- Uptime ---"
system("uptime")

puts "\n--- CPU Temperature ---"

# SSHサービスの稼働状況を確認する
def get_ssh_status
  service_status = `systemctl is-active ssh`.strip

  if service_status == "active"
    "NORMAL"
  else
    "WARNING"
  end
end

# ---Monitoring methods ---

# CPU使用率が高いプロセス上位5件を取得する
def get_top_processes
  begin
    process_info = `ps -eo pid,stat,comm,%cpu,%mem --sort=-%cpu`
    command_status = $?
  rescue SystemCallError => e
    warn "Top Processesの起動失敗: #{e.message}"
    return nil
  end
  
  unless command_status.success?
    warn "Top Peocessesの取得失敗: psの終了コード　#{command_status.exitstatus}"
    return nil
  end

  lines = process_info.lines.drop(1).first(5)

  lines.map do |line|
    pid, stat, command, cpu, memory = line.split

    {
      pid: pid.to_i,
      stat: stat,
      command: command,
      cpu: cpu.to_f,
      memory: memory.to_f
    }
  end
end


# Load Averageを取得してHashで返す
def get_load_average
  begin
    load_info = File.read("/proc/loadavg").split

    {
      one_minute: load_info[0].to_f,
      five_minutes: load_info[1].to_f,
      fifteen_minutes: load_info[2].to_f
    }
  rescue SystemCallError => e
    warn "Load Averageの取得失敗: #{e.message}"
    nil
  end
end

# メモリとSwapの情報を取得し、それぞれの使用率を計算する

def get_memory_swap_usage
  memory_info = `free -m`

  memory_line = memory_info.lines.find { |line| line.start_with?("Mem:") }
  swap_line = memory_info.lines.find { |line| line.start_with?("Swap:") }

  memory_values = memory_line.split
  swap_values = swap_line.split

  total_memory= memory_values[1].to_f
  available_memory = memory_values[6].to_f

  total_swap = swap_values[1].to_f
  used_swap = swap_values[2].to_f

  memory_usage = ((total_memory - available_memory) / total_memory * 100).round(1)
  swap_usage = total_swap.zero? ? 0.0 : (used_swap / total_swap * 100).round(1)

  {
  raw: memory_info,
  memory_usage: memory_usage,
  swap_usage: swap_usage
  }

end

def write_report(cpu_temperature, 
                 disk_usage, 
                 memory_usage,
                 swap_usage, 
                 load_average,
                 system_status,
                 overall_status,
                 system_message,
                 top_processes)

    report_path = File.join(__dir__, "system_report.txt")

    File.open(report_path, "w") do |file|
    
    generated_at = Time.now.strftime('%Y-%m-%d %H:%M:%S %z')
    puts "Report generated at: #{generated_at}"
    file.puts "Report generated at: #{generated_at}"
    file.puts
    file.puts "--- System Summary ---"
    
    file.puts "CPU temperature: #{cpu_temperature} C"
    if disk_usage.nil?
      file.puts "Disk usage: 取得失敗"
    else
      file.puts "Disk usage: #{disk_usage}%"
    end

    file.puts "Memory usage: #{memory_usage}%"
    file.puts "Swap usage: #{swap_usage}%"

    file.puts "Load Average:"

    if load_average
      file.puts format("1 min : %.2f", load_average[:one_minute])
      file.puts format("5 min : %.2f", load_average[:five_minutes])
      file.puts format("15 min: %.2f", load_average[:fifteen_minutes])
    else
      file.puts "取得失敗"
    end

    file.puts "\n--- Top Processes ---"
    
  if top_processes
    top_processes.each do |process|
      file.puts "PID #{process[:pid]} | #{process[:command]} | " \
                "CPU #{process[:cpu]}% | MEM #{process[:memory]}% | " \
                "STAT #{process[:stat]}"
    end 
  else
    file.puts "Top Processes: 取得失敗"
  end
   

    system_status.each do |name, status|
      display_name =
        if [:cpu, :ssh].include?(name)
          name.to_s.upcase
        else
          name.to_s.capitalize
        end
      file.puts "#{display_name} status: #{status}"
    end    

    file.puts "Overall status: #{overall_status}"
    file.puts "System message: #{system_message}"
  end

  puts "Report saved to: #{report_path}"
end


# 各監視項目の状態からシステム全体の状態を判定する
def overall_status_from(statuses)
    if statuses.include?("WARNING")
      "WARNING"
    elsif statuses.include?("WARM")
      "WARM"
    else
      "NORMAL"
    end
end

# dfの出力から「xx％」の数値部分だけを抽出してIntegerへ格納
def get_disk_usage
  disk_info = `df -h /`
  command_status = $?

  unless command_status.success?
    warn "Disk usageの取得失敗: dfの終了コード #{command_status.exitstatus}"
    return nil
  end

  usage_match = disk_info.match(/(\d+)%/)
  unless usage_match
    warn "Disk usageの取得失敗: dfの出力に使用率が見つかりません"
    return nil
  end

  usage_match[1].to_i
rescue SystemCallError => e
  warn "Disk usageの取得失敗: #{e.message}"
  nil
end

# 使用率と2つの閾値から NORMAL / WARM / WARNING を判定
def status_from_value(usage, warm_threshold, warning_threshold)
    if usage >= warning_threshold
        "WARNING"
    elsif usage >= warm_threshold
        "WARM"
    else
        "NORMAL"
    end
end

# vcgencmdからCPU温度を取得してFloatとして返す
def get_cpu_temperature
    cpu_info = `vcgencmd measure_temp`
    cpu_info.match(/[\d.]+/)[0].to_f
end

load_average = get_load_average

puts "\n--- Load Average ---"

if load_average
  puts format("1 min : %.2f", load_average[:one_minute])
  puts format("5 min : %.2f", load_average[:five_minutes])
  puts format("15 min: %.2f", load_average[:fifteen_minutes])
else
  puts "Load Average : 獲得失敗"
end

# --- CPU Monitoring ---

cpu_temperature = get_cpu_temperature

# CPU温度に応じて状態を判定
cpu_status = status_from_value(cpu_temperature, 50, 70)

# --- Process monitoring ---
top_processes = get_top_processes

puts "\n--- Top Processes ---"

if top_processes
  top_processes.each do |process|
    puts "PID #{process[:pid]} | #{process[:command]} |" \
       "CPU #{process[:cpu]}% | MEM #{process[:memory]}% | " \
       "STAT #{process[:stat]}"
    end

else 
  puts "Top Processes: 取得失敗"
end

# --- Disk monitoring ---

disk_usage = get_disk_usage

if disk_usage.nil?
  puts "Disk usage: 取得失敗"
  disk_status = "WARNING"
else
  puts "Disk usage: #{disk_usage}%"
  disk_status = status_from_value(disk_usage, 70, 90)
end

puts "Disk status: #{disk_status}"
history_path = File.join(__dir__, "system_history.csv")
recorded_at = Time.now.strftime("%Y-%m-%d %H:%M:%S %z")

begin
  File.open(history_path, "a") do |file|
    file.flock(File::LOCK_EX)
    csv = CSV.new(file)
    csv << %w[recorded_at disk_usage_percent disk_status] if file.size.zero?
    csv << [recorded_at, disk_usage, disk_status]
  end
rescue SystemCallError, IOError => e
  warn "監視履歴の保存に失敗しました: #{e.message}"
end

# --- Memory and Swap monitoring ---

puts "\n--- Memory Usage ---"

# free -mでメモリとSwapの使用状況をMB単位で取得

memory_swap = get_memory_swap_usage

puts memory_swap[:raw]

memory_usage = memory_swap[:memory_usage]
swap_usage = memory_swap[:swap_usage]

swap_status = status_from_value(swap_usage, 70, 90)
memory_status = status_from_value(memory_usage, 70, 90)

puts "Swap usage: #{swap_usage}%" 
puts "Swap status: #{swap_status}"  

puts "Memory usage: #{memory_usage}%"
puts "Memory status: #{memory_status}"

# CPU・Disk・Memory・Swap・SSHのうち最も深刻な状態をシステム全体の状態とする

ssh_status = get_ssh_status

system_status = {
  cpu: cpu_status,
  disk: disk_status,
  memory: memory_status,
  swap: swap_status,
  ssh: ssh_status,
}

if load_average.nil?
  system_status[:load_average] = "WARNING"
end

if top_processes.nil?
  system_status[:top_processes] = "WARNING"
end

puts system_status

# 各監視項目のうち、最も深刻な状態をシステム全体の状態とする
statuses = system_status.values

overall_status = overall_status_from(statuses)

"ALERT: System Status is WARNING. Please check the monitoring results and error messages."

# CPU・Disk・Memory・Swapのうち最も深刻な状態をシステム全体の状態とする
statuses = system_status.values

overall_status = overall_status_from(statuses)

# システム全体の状態に応じて、人が理解しやすいメッセージを返す
def message_from_status(status)
    case status
    when "WARNING"
      "ALERT: System Status is WARNING. Please check CPU, Disk, Memory, and Swap."
    when "WARM"
      "NOTICE: System Status is WARM. Please monitor the system."
    else
        "OK: System Status is NORMAL."
    end
end

system_message = message_from_status(overall_status)

puts "System message: #{system_message}"

write_report(
  cpu_temperature,
  disk_usage, 
  memory_usage, 
  swap_usage, 
  load_average,
  system_status,
  overall_status, 
  system_message,
  top_processes
)

puts "--- System Summary ---"

system_status.each do |name, status|
  display_name = 
    if [:cpu, :ssh].include?(name)
      name.to_s.upcase
    else
      name.to_s.capitalize
    end

  puts "#{display_name}_status: #{status}"
  end

  puts "Overall_status: #{overall_status}"

def show_disk_history(limit = 5)
    history_path = File.join(__dir__, "system_history.csv")

    File.open(history_path, "r") do |file|
      file.flock(File::LOCK_SH)
      rows = CSV.read(file, headers: true)

      puts
      puts "--- Recent Disk History (Up to #{limit} records) ---"

      rows.each.to_a.last(limit).each do |row|
        usage = row["disk_usage_percent"]
        usage_text = usage.nil? || usage.empty? ? "取得失敗" : "#{usage}%"

        puts "#{row['recorded_at']} | Disk usage: #{usage_text} | #{row['disk_status']}"
      end
    
    warning_rows = rows.each.select do |row|
      row["disk_status"] == "WARNING"
    end

    puts
    puts "--- Disk Warning History (up to #{limit} records) ---"

    warning_rows.last(limit).each do |row|
      usage = row["disk_usage_percent"]
      usage_text = usage.nil? || usage.empty? ? "取得失敗" : "#{usage}%"

      puts "#{row['recorded_at']} | Disk usage: #{usage_text} | #{row['disk_status']}"
    end

    puts "WARNINGの記録はありません" if warning_rows.empty?
  end
  rescue SystemCallError, IOError, CSV::MalformedCSVError => e
    warn "監視履歴の読み込みに失敗しました: #{e.message}"
  end

show_disk_history(history_limit)



